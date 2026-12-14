from datetime import timedelta

from django.conf import settings
from django.contrib.auth.hashers import check_password
from django.contrib.auth.password_validation import validate_password
from django.core.cache import cache
from django.core.exceptions import ValidationError
from django.db import transaction
from django.utils import timezone
from django.utils.crypto import constant_time_compare
from drf_spectacular.utils import extend_schema
from rest_framework import serializers
from rest_framework.exceptions import AuthenticationFailed
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from .auth import digest
from .delivery import queue_event, reset_code
from .models import PasswordChallenge, Session, User


class RequestForm(serializers.Serializer):
    email = serializers.EmailField(max_length=254)


class ConfirmForm(RequestForm):
    code = serializers.RegexField(r"^[0-9]{8}$")
    new_password = serializers.CharField(write_only=True, trim_whitespace=False, max_length=512)


class ResetView(APIView):
    permission_classes = [AllowAny]
    authentication_classes = []
    throttle_scope = "auth"


class RequestReset(ResetView):
    @extend_schema(request=RequestForm, responses={202: None, 503: None})
    @transaction.atomic
    def post(self, request):
        form = RequestForm(data=request.data)
        form.is_valid(raise_exception=True)
        if not settings.MAIL_ENABLED:
            return Response({"detail": "Password recovery is unavailable."}, status=503)
        email = form.validated_data["email"].lower()
        if cache.add("reset:" + digest(email.encode()), True, timeout=60):
            user = User.objects.select_for_update().filter(email=email, is_active=True).first()
            if user and user.has_usable_password():
                PasswordChallenge.objects.filter(user=user).delete()
                challenge = PasswordChallenge.objects.create(
                    user=user,
                    password_tag=user.get_session_auth_hash(),
                    expires_at=timezone.now() + timedelta(minutes=15),
                )
                queue_event(user, "reset", challenge=challenge)
        return Response(status=202)


class ConfirmReset(ResetView):
    @extend_schema(request=ConfirmForm, responses={204: None})
    @transaction.atomic
    def post(self, request):
        form = ConfirmForm(data=request.data)
        form.is_valid(raise_exception=True)
        data = form.validated_data
        user = (
            User.objects.select_for_update()
            .filter(email=data["email"].lower(), is_active=True)
            .first()
        )
        challenge = (
            PasswordChallenge.objects.select_for_update().filter(user=user).first()
            if user
            else None
        )
        invalid = Response({"detail": "Invalid or expired code."}, status=400)
        if (
            not challenge
            or challenge.expires_at <= timezone.now()
            or challenge.failures >= 5
            or challenge.password_tag != user.get_session_auth_hash()
        ):
            return invalid
        if not constant_time_compare(reset_code(challenge), data["code"]):
            challenge.failures += 1
            challenge.save(update_fields=["failures"])
            return invalid
        replace_password(user, data["new_password"])
        return Response(status=204)


def replace_password(user, new_password):
    """Both callers hold the user row lock until revocation and notification commit."""
    from .developer.profile import revoke

    try:
        validate_password(new_password, user=user)
    except ValidationError as exc:
        raise serializers.ValidationError({"new_password": exc.messages}) from exc
    user.set_password(new_password)
    user.save(update_fields=["password"])
    revoke(user)
    PasswordChallenge.objects.filter(user=user).delete()
    Session.objects.filter(user=user).delete()
    queue_event(user, "password_changed")


class ChangePasswordForm(serializers.Serializer):
    current_password = serializers.CharField(write_only=True, trim_whitespace=False, max_length=512)
    new_password = serializers.CharField(write_only=True, trim_whitespace=False, max_length=512)


class ChangePassword(APIView):
    throttle_scope = "auth"

    @extend_schema(request=ChangePasswordForm, responses={204: None, 400: None, 401: None})
    @transaction.atomic
    def post(self, request):
        form = ChangePasswordForm(data=request.data)
        form.is_valid(raise_exception=True)
        data = form.validated_data

        # Recheck after taking the lock in case a reset or logout raced authentication.
        user = User.objects.select_for_update().filter(pk=request.user.pk, is_active=True).first()
        if (
            not user
            or not Session.objects.select_for_update()
            .filter(
                pk=request.auth.pk,
                user=user,
                password_tag=user.get_session_auth_hash(),
                expires_at__gt=timezone.now(),
            )
            .exists()
        ):
            raise AuthenticationFailed("Invalid or expired session.")
        if not check_password(data["current_password"], user.password):
            raise serializers.ValidationError({"current_password": ["Incorrect current password."]})
        if data["current_password"] == data["new_password"]:
            raise serializers.ValidationError({"new_password": ["Choose a different password."]})
        replace_password(user, data["new_password"])
        return Response(status=204)
