import hashlib

from django.utils import timezone
from django.utils.crypto import constant_time_compare
from drf_spectacular.extensions import OpenApiAuthenticationExtension
from rest_framework.authentication import BaseAuthentication, get_authorization_header
from rest_framework.exceptions import AuthenticationFailed

from .models import Session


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
