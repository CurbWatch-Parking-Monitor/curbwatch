import secrets
from datetime import timedelta

from django.contrib.auth import authenticate
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError as DjangoValidationError
from django.db import IntegrityError, transaction
from django.utils import timezone
from drf_spectacular.utils import extend_schema
from rest_framework import serializers, status
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from .auth import digest, verified_account
from .delivery import queue_event
from .models import Session, Stay, User


class Profile(serializers.ModelSerializer):
    class Meta:
        model = User
        fields = ["id", "email", "first_name", "last_name"]


class Credentials(serializers.Serializer):
    email = serializers.EmailField(max_length=254)
    password = serializers.CharField(write_only=True, trim_whitespace=False, max_length=512)

    def validate_email(self, value):
        return value.lower()


class Registration(Credentials):
    first_name = serializers.CharField(max_length=150)
    last_name = serializers.CharField(max_length=150)

    def validate(self, attrs):
        try:
            validate_password(attrs["password"], user=User(**attrs))
        except DjangoValidationError as exc:
            raise serializers.ValidationError({"password": exc.messages}) from exc
        return attrs


class LoginResult(serializers.Serializer):
    token = serializers.CharField()
    expires_at = serializers.DateTimeField()
    user = Profile()


@transaction.atomic
def issue_session(user, code):
    token = secrets.token_urlsafe(32)
    session = Session.objects.create(
        user=user,
        digest=digest(token.encode()),
        expires_at=timezone.now() + timedelta(days=30),
        password_tag=user.get_session_auth_hash(),
    )
    queue_event(user, "signup" if code == 201 else "login")
    return Response(
        LoginResult({"token": token, "expires_at": session.expires_at, "user": user}).data,
        status=code,
        headers={"Cache-Control": "no-store"},
    )


class Signup(APIView):
    authentication_classes = []
    permission_classes = [AllowAny]
    throttle_scope = "auth"

    @extend_schema(request=Registration, responses={201: LoginResult})
    def post(self, request):
        form = Registration(data=request.data)
        form.is_valid(raise_exception=True)
        try:
            with transaction.atomic():
                user = User.objects.create_user(**form.validated_data)
                return issue_session(user, status.HTTP_201_CREATED)
        except IntegrityError:
            if User.objects.filter(email=form.validated_data["email"]).exists():
                raise serializers.ValidationError(
                    {"email": ["An account with this email already exists."]}
                ) from None
            raise


class Login(APIView):
    authentication_classes = []
    permission_classes = [AllowAny]
    throttle_scope = "auth"

    @extend_schema(request=Credentials, responses=LoginResult)
    def post(self, request):
        form = Credentials(data=request.data)
        form.is_valid(raise_exception=True)
        user = authenticate(request=request, **form.validated_data)
        if user is None:
            return Response({"detail": "Invalid email or password."}, status=401)
        return issue_session(user, status.HTTP_200_OK)


class Me(APIView):
    throttle_scope = "private"

    @extend_schema(responses=Profile)
    def get(self, request):
        return Response(Profile(request.user).data, headers={"Cache-Control": "no-store"})


class Logout(APIView):
    throttle_scope = "private"

    @extend_schema(request=None, responses={204: None})
    def post(self, request):
        request.auth.delete()
        return Response(status=204)


class DeletionForm(serializers.Serializer):
    current_password = serializers.CharField(write_only=True, trim_whitespace=False, max_length=512)


class DeleteAccount(APIView):
    throttle_scope = "auth"

    @extend_schema(request=DeletionForm, responses={204: None, 400: None, 401: None})
    @transaction.atomic
    def post(self, request):
        form = DeletionForm(data=request.data)
        form.is_valid(raise_exception=True)
        user = verified_account(request, form.validated_data["current_password"])
        # Stays use PROTECT. Other private records cascade from this account.
        Stay.objects.filter(user=user).delete()
        user.delete()
        return Response(status=status.HTTP_204_NO_CONTENT)
