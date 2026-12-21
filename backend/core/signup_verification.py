"""Verify ownership before creating an account or issuing either kind of session."""

import base64
import logging
from collections import Counter
from datetime import timedelta

from cryptography.fernet import Fernet
from django.conf import settings
from django.core.mail import send_mail
from django.db import transaction
from django.utils import timezone
from django.utils.crypto import constant_time_compare, salted_hmac
from rest_framework.response import Response

from .models import SignupChallenge, User

log = logging.getLogger(__name__)
LIFETIME = timedelta(minutes=15)
RESEND = timedelta(seconds=60)
MAX_FAILURES = 5


def address_key(email):
    return salted_hmac("signup-address", email.strip().lower(), algorithm="sha256").hexdigest()


def signup_code(challenge):
    # Keep this entirely separate from the eight-digit password recovery codes.
    mac = salted_hmac("signup-code", challenge.nonce.bytes, algorithm="sha256").digest()
    return f"{int.from_bytes(mac, 'big') % 1_000_000:06d}"


def _mailbox():
    key = salted_hmac("signup-delivery", "v1", algorithm="sha256").digest()
    return Fernet(base64.urlsafe_b64encode(key))


def send_code(email):
    unavailable = Response({"detail": "Email verification is temporarily unavailable."}, status=503)
    if "mail" not in settings.DELIVERY_PROVIDERS:
        return unavailable
    if User.objects.filter(email=email).exists():
        return Response({"email": ["An account with this email already exists."]}, status=400)
    now = timezone.now()
    key = address_key(email)
    with transaction.atomic():
        pending = {"recipient": _mailbox().encrypt(email.encode()), "due": now}
        challenge, created = SignupChallenge.objects.select_for_update().get_or_create(
            address_key=key, defaults=pending
        )
        if not created:
            if now - challenge.created_at < RESEND:
                return Response(
                    {"detail": "Please wait a minute before requesting another code."},
                    status=429,
                    headers={"Retry-After": "60"},
                )
            SignupChallenge(address_key=key, **pending).save(force_update=True)
    return Response(status=202, headers={"Cache-Control": "no-store"})


def flush_signup_codes(limit):
    """The pending proof doubles as an outbox until a user exists."""
    counts = Counter()
    if "mail" not in settings.DELIVERY_PROVIDERS:
        return counts
    for _ in range(limit):
        with transaction.atomic():
            now = timezone.now()
            item = (
                SignupChallenge.objects.select_for_update(skip_locked=True)
                .filter(due__lte=now, created_at__gt=now - LIFETIME)
                .order_by("due")
                .first()
            )
            if item is None:
                break
            try:
                address = _mailbox().decrypt(bytes(item.recipient)).decode()
                sent = send_mail(
                    "Verify your CurbWatch email",
                    f"Your CurbWatch verification code is {signup_code(item)}. "
                    "Enter it within 15 minutes of your request to create your account. "
                    "Never share this code. If you did not request it, ignore this email.",
                    settings.DEFAULT_FROM_EMAIL,
                    [address],
                )
                if sent != 1:
                    raise RuntimeError("Email not accepted")
            except Exception as exc:
                # Provider errors can include addresses. Only log the exception type.
                log.warning("Verification delivery failed (%s)", type(exc).__name__)
                item.attempts += 1
                if item.attempts >= 6:
                    item.delete()
                    counts["failed"] += 1
                else:
                    item.due = now + timedelta(seconds=10 * 2 ** (item.attempts - 1))
                    item.save(update_fields=["due", "attempts"])
                    counts["pending"] += 1
                continue
            item.recipient = b""
            item.due = None
            item.save(update_fields=["recipient", "due"])
            counts["sent"] += 1
    return counts


def cancel_code(email):
    SignupChallenge.objects.filter(pk=address_key(email)).delete()


def consume_code(email, code):
    """The caller holds the transaction through account creation and session issuance."""
    challenge = SignupChallenge.objects.select_for_update().filter(pk=address_key(email)).first()
    if (
        not challenge
        or challenge.due is not None
        or challenge.created_at + LIFETIME <= timezone.now()
    ):
        return False
    if challenge.failures >= MAX_FAILURES:
        return False
    if not constant_time_compare(signup_code(challenge), code):
        challenge.failures += 1
        challenge.save(update_fields=["failures"])
        return False
    challenge.delete()
    return True
