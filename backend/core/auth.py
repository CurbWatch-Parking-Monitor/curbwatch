import hashlib

from django.contrib.auth.hashers import check_password
from django.utils import timezone
from django.utils.crypto import constant_time_compare
from drf_spectacular.extensions import OpenApiAuthenticationExtension
from rest_framework.authentication import BaseAuthentication, get_authorization_header
from rest_framework.exceptions import AuthenticationFailed, ValidationError

from .models import Session, User


def valid_session(token, *, browser):
    session = (
        Session.objects.select_related("user")
        .filter(
            digest=digest(token),
            browser=browser,
            expires_at__gt=timezone.now(),
            user__is_active=True,
        )
        .first()
    )
    if session and constant_time_compare(
        session.password_tag, session.user.get_session_auth_hash()
    ):
        return session.user, session
    raise AuthenticationFailed("Invalid or expired session.")


def digest(token):
    return hashlib.sha256(token).hexdigest()


class BearerAuthentication(BaseAuthentication):
    def authenticate_header(self, request):
        return "Bearer"

    def authenticate(self, request):
        parts = get_authorization_header(request).split()
        if not parts:
            return None
        if len(parts) == 2 and parts[0].lower() == b"bearer":
            return valid_session(parts[1], browser=False)
        raise AuthenticationFailed("Invalid or expired session.")


class BearerSchema(OpenApiAuthenticationExtension):
    target_class = BearerAuthentication
    name = "bearerAuth"

    def get_security_definition(self, auto_schema):
        return {"type": "http", "scheme": "bearer"}


def locked_session_user(request):
    """Inside a transaction, serialize account writes and recheck expiry or revocation."""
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
    return user


def verified_account(request, password):
    """Called inside a transaction for password changes and permanent deletion."""
    user = locked_session_user(request)
    if not check_password(password, user.password):
        raise ValidationError({"current_password": ["Incorrect current password."]})
    return user
