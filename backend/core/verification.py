"""Email ownership checks for the current app account."""

from datetime import timedelta

from django.conf import settings
from django.db import transaction
from django.utils import timezone
from django.utils.crypto import constant_time_compare
from drf_spectacular.utils import extend_schema
from rest_framework import serializers
from rest_framework.exceptions import Throttled
from rest_framework.response import Response
from rest_framework.views import APIView

from .auth import locked_session_user
from .delivery import queue_event, verification_code
from .models import EmailChallenge


def queue_verification(user):
    """Caller has just inserted or locked this unverified user in the same transaction."""
    if "mail" not in settings.DELIVERY_PROVIDERS:
        return False
    prior = EmailChallenge.objects.select_for_update().filter(user=user).first()
    now = timezone.now()
    if prior:
        wait = (prior.requested_at + timedelta(minutes=1) - now).total_seconds()
        if wait > 0 and prior.matches(user):
            raise Throttled(wait=wait)
        # Cascades to the old delivery, including any scheduled retry.
        prior.delete()
    challenge = EmailChallenge.objects.create(
        user=user,
        email_digest=user.email_digest,
        password_tag=user.get_session_auth_hash(),
        requested_at=now,
        expires_at=now + timedelta(minutes=15),
    )
    queue_event(user, "verify_email", verification=challenge)
    return True


class RequestVerification(APIView):
    throttle_scope = "auth"

    @extend_schema(request=None, responses={202: None, 204: None, 429: None, 503: None})
    @transaction.atomic
    def post(self, request):
        """Send a code to the signed-in account. Already verified addresses return 204."""
        user = locked_session_user(request)
        if user.email_verified:
            return Response(status=204)
        if not queue_verification(user):
            return Response({"detail": "Email delivery is unavailable."}, status=503)
        return Response(status=202)


class VerificationCode(serializers.RegexField):
    def to_internal_value(self, data):
        # DRF normally coerces numbers to strings. Codes can start with zero.
        if not isinstance(data, str):
            self.fail("invalid")
        return super().to_internal_value(data)


class VerificationForm(serializers.Serializer):
    code = VerificationCode(r"\A[0-9]{8}\Z", trim_whitespace=False, write_only=True)


class ConfirmVerification(APIView):
    throttle_scope = "auth"

    @extend_schema(request=VerificationForm, responses={204: None, 400: None, 429: None})
    @transaction.atomic
    def post(self, request):
        """Verify the signed-in account's current address with its latest eight-digit code."""
        form = VerificationForm(data=request.data)
        form.is_valid(raise_exception=True)
        user = locked_session_user(request)
        challenge = EmailChallenge.objects.select_for_update().filter(user=user).first()
        invalid = Response({"detail": "Invalid or expired code."}, status=400)
        if not challenge or not challenge.usable(user, timezone.now()):
            return invalid
        if not constant_time_compare(verification_code(challenge), form.validated_data["code"]):
            challenge.failures += 1
            challenge.save(update_fields=["failures"])
            return invalid
        user.verified_email_digest = challenge.email_digest
        user.save(update_fields=["verified_email_digest"])
        challenge.delete()
        return Response(status=204)
