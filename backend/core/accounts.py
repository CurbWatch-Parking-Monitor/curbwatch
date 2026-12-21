import secrets
from datetime import timedelta

from django.contrib.auth import authenticate
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError as DjangoValidationError
from django.db import IntegrityError, transaction
from django.middleware.csrf import rotate_token
from django.utils import timezone
from drf_spectacular.utils import extend_schema
from rest_framework import serializers, status
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from .auth import digest, verified_account
from .delivery import queue_event
from .models import DriverSettings, Session, Stay, User
from .signup_verification import cancel_code, consume_code, send_code
from .verification import VerificationCode, queue_verification


class Profile(serializers.ModelSerializer):
    email_verified = serializers.BooleanField(read_only=True)

    class Meta:
        model = User
        fields = ["id", "email", "email_verified", "first_name", "last_name"]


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
            validate_password(
                attrs["password"],
                user=User(
                    email=attrs["email"],
                    first_name=attrs["first_name"],
                    last_name=attrs["last_name"],
                ),
            )
        except DjangoValidationError as exc:
            raise serializers.ValidationError({"password": exc.messages}) from exc
        return attrs


class LoginResult(serializers.Serializer):
    token = serializers.CharField()
    expires_at = serializers.DateTimeField()
    user = Profile()


WEB_COOKIE = "__Host-curbwatch"


@transaction.atomic
def issue_session(user, code, browser_request=None, *, documents=None):
    if documents:
        # Record the versions supplied by the client at sign-in, never a grant of
        # permission for a specific stay or plate. Keep older clients compatible.
        row, _ = DriverSettings.objects.select_for_update().get_or_create(user=user)
        row.preferences["acceptance"] = {**documents, "date": timezone.now().isoformat()}
        row.save()
    token = secrets.token_urlsafe(32)
    session = Session.objects.create(
        user=user,
        digest=digest(token.encode()),
        browser=browser_request is not None,
        expires_at=timezone.now() + timedelta(days=30),
        password_tag=user.get_session_auth_hash(),
    )
    if code == status.HTTP_201_CREATED:
        if user.email_verified:
            queue_event(user, "signup")
        else:
            queue_verification(user)
    else:
        queue_event(user, "login")
    if browser_request is not None:
        old = browser_request.COOKIES.get(WEB_COOKIE)
        if old:
            Session.objects.filter(browser=True, digest=digest(old.encode())).delete()
        rotate_token(browser_request)
        response = Response(
            {"user": Profile(user).data, "expires_at": session.expires_at}, status=code
        )
        response.set_cookie(
            WEB_COOKIE, token, max_age=30 * 86400, secure=True, httponly=True, samesite="Lax"
        )
        return response
    return Response(
        LoginResult({"token": token, "expires_at": session.expires_at, "user": user}).data,
        status=code,
        headers={"Cache-Control": "no-store"},
    )


def document_versions(request):
    if "privacy_version" not in request.data and "terms_version" not in request.data:
        return None
    return {
        key: serializers.DateField().run_validation(request.data.get(key + "_version")).isoformat()
        for key in ("privacy", "terms")
    }


class SignupForm(Registration):
    # Released v1 clients omit this field and verify after signup. If present,
    # it must be a valid six-digit proof, including any leading zeros.
    code = VerificationCode(r"\A[0-9]{6}\Z", required=False, trim_whitespace=False, write_only=True)


class SendSignupCode(APIView):
    authentication_classes = []
    permission_classes = [AllowAny]
    throttle_scope = "auth"

    @extend_schema(request=Registration, responses={202: None, 400: None, 429: None, 503: None})
    def post(self, request):
        form = Registration(data=request.data)
        form.is_valid(raise_exception=True)
        document_versions(request)
        return send_code(form.validated_data["email"])


class Signup(APIView):
    browser = False
    authentication_classes = []
    permission_classes = [AllowAny]
    throttle_scope = "auth"

    @extend_schema(request=SignupForm, responses={201: LoginResult, 400: None})
    def post(self, request):
        form = SignupForm(data=request.data)
        form.is_valid(raise_exception=True)
        fields = form.validated_data.copy()
        code = fields.pop("code", None)
        try:
            with transaction.atomic():
                if code is None:
                    # A signup on a released client supersedes any pending
                    # pre-registration email without inheriting its proof.
                    cancel_code(fields["email"])
                elif not consume_code(fields["email"], code):
                    # Return normally so a failed guess commits its attempt.
                    return Response(
                        {
                            "code": [
                                "Invalid or expired code. Check your email or request a new code."
                            ]
                        },
                        status=400,
                    )
                user = User.objects.create_user(**fields)
                if code is not None:
                    user.verified_email_digest = user.email_digest
                    user.save(update_fields=["verified_email_digest"])
                return issue_session(
                    user,
                    status.HTTP_201_CREATED,
                    request if self.browser else None,
                    documents=document_versions(request),
                )
        except IntegrityError:
            if User.objects.filter(email=form.validated_data["email"]).exists():
                raise serializers.ValidationError(
                    {"email": ["An account with this email already exists."]}
                ) from None
            raise


class Login(APIView):
    browser = False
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
        return issue_session(
            user,
            status.HTTP_200_OK,
            request if self.browser else None,
            documents=document_versions(request),
        )


class SessionProfile(Profile):
    expires_at = serializers.DateTimeField(required=False)

    class Meta(Profile.Meta):
        fields = [*Profile.Meta.fields, "expires_at"]


class Me(APIView):
    throttle_scope = "private"

    @extend_schema(responses=SessionProfile)
    def get(self, request):
        profile = dict(Profile(request.user).data)
        if not request.auth.browser:
            profile["expires_at"] = request.auth.expires_at
        return Response(profile, headers={"Cache-Control": "no-store"})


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
