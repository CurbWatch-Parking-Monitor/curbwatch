"""Transactional outbox. One channel's outage must not block other deliveries."""

import hashlib
import hmac
import logging
import time
from datetime import timedelta
from functools import lru_cache

import httpx
import jwt
from django.conf import settings
from django.core.mail import send_mail
from django.db import transaction
from django.utils import timezone
from google.auth.transport.requests import Request
from google.oauth2 import service_account

from .models import Delivery, PushDevice
from .signup_verification import flush_signup_codes

log = logging.getLogger(__name__)
MESSAGES = {
    "signup": ("Welcome to CurbWatch", "Your CurbWatch account is ready."),
    "login": (
        "New CurbWatch sign-in",
        "Someone signed in to your CurbWatch account. If this wasn't you, reset your password now.",
    ),
    "password_changed": (
        "Your CurbWatch password changed",
        "Your password changed and all devices were signed out. If this wasn't you, reset your password immediately.",
    ),
    "push_test": (
        "CurbWatch test alert",
        "This iPhone received a push notification from CurbWatch.",
    ),
    "new_ticket": ("New parking ticket", "A new ticket was found. Open CurbWatch for details."),
    "ticket_status": (
        "Parking ticket updated",
        "A ticket status or balance changed. Open CurbWatch for details.",
    ),
}


def _code(purpose, challenge):
    # Reproducible by the worker without storing the short secret or putting it on RabbitMQ.
    mac = hmac.digest(settings.SECRET_KEY.encode(), purpose + challenge.nonce.bytes, hashlib.sha256)
    return f"{int.from_bytes(mac, 'big') % 100_000_000:08d}"


def reset_code(challenge):
    return _code(b"password-reset:", challenge)


def verification_code(challenge):
    return _code(b"email-verification:", challenge)


def queue_event(user, event, *, notification=None, challenge=None, verification=None):
    if "mail" in settings.DELIVERY_PROVIDERS:
        Delivery.objects.create(
            user=user,
            event=event,
            notification=notification,
            challenge=challenge,
            verification=verification,
        )
    if notification:
        for device in PushDevice.objects.filter(
            session__user=user,
            session__expires_at__gt=timezone.now(),
            platform__in=settings.PUSH_PLATFORMS,
        ):
            Delivery.objects.create(
                user=user, event=event, notification=notification, device=device
            )


# Each prefork child sends one delivery at a time.
_apple_token = None


def apple_authorization():
    global _apple_token
    now = int(time.time())
    if _apple_token and 0 <= now - _apple_token[0] < 2700:
        return _apple_token[1]
    token = jwt.encode(
        {"iss": settings.APNS_TEAM_ID, "iat": now},
        settings.APNS_PRIVATE_KEY,
        algorithm="ES256",
        headers={"kid": settings.APNS_KEY_ID},
    )
    _apple_token = (now, token)
    return token


@lru_cache(maxsize=1)
def google_credentials():
    return service_account.Credentials.from_service_account_info(
        settings.FCM_CREDENTIALS, scopes=["https://www.googleapis.com/auth/firebase.messaging"]
    )


class InvalidDevice(Exception):
    pass


def push(device, title, body, event_id, *, preview=False, destination="vehicles"):
    if device.platform == "ios":
        host = "api.sandbox.push.apple.com" if settings.APNS_SANDBOX else "api.push.apple.com"
        token = apple_authorization()
        with httpx.Client(http2=True, timeout=10) as client:
            result = client.post(
                f"https://{host}/3/device/{device.token}",
                headers={
                    "authorization": f"bearer {token}",
                    "apns-topic": settings.APNS_BUNDLE_ID,
                    "apns-push-type": "alert",
                    "apns-id": str(event_id),
                    "apns-expiration": "0" if preview else str(int(time.time()) + 3600),
                },
                json={
                    "aps": {"alert": {"title": title, "body": body}, "sound": "default"},
                    "destination": "test" if preview else destination,
                },
            )
        if result.status_code == 410 or (
            result.status_code == 400
            and result.json().get("reason") in {"BadDeviceToken", "DeviceTokenNotForTopic"}
        ):
            raise InvalidDevice
    elif device.platform == "android":
        creds = google_credentials()
        if not creds.valid:
            creds.refresh(Request())
        result = httpx.post(
            f"https://fcm.googleapis.com/v1/projects/{creds.project_id}/messages:send",
            headers={"Authorization": f"Bearer {creds.token}"},
            timeout=10,
            json={
                "message": {
                    "token": device.token,
                    "notification": {"title": title, "body": body},
                    "android": {"ttl": "3600s", "notification": {"tag": str(event_id)}},
                }
            },
        )
        if result.status_code == 404 and any(
            d.get("errorCode") == "UNREGISTERED"
            for d in result.json().get("error", {}).get("details", [])
        ):
            raise InvalidDevice
    elif device.platform == "web":
        import json

        from .webpush import send

        if not send(json.loads(device.token), title, body, str(event_id), destination):
            raise InvalidDevice
        return
    else:
        raise ValueError("Unsupported platform")
    result.raise_for_status()


def transmit(item):
    user = item.user
    now = timezone.now()
    if not user.is_active or now - item.created_at > timedelta(hours=24):
        return "cancelled"
    if item.event == "friend_activity":
        from .friends.social_push import transmit_activity

        return transmit_activity(item)
    preview = item.event == "push_test"
    if preview and (
        not item.device_id
        or item.device.platform != "ios"
        or now - item.created_at > timedelta(minutes=2)
    ):
        return "cancelled"
    if item.verification_id:
        verification = item.verification
        if item.device_id or not verification.usable(user, now):
            return "cancelled"
        title = "Verify your CurbWatch email"
        body = (
            "Welcome to CurbWatch!\n\n"
            f"Enter {verification_code(verification)} in CurbWatch to verify your email address. "
            "The code expires 15 minutes after your request. Never share this code. "
            "If you didn't request it, ignore this email."
        )
    elif item.challenge_id:
        challenge = item.challenge
        if (
            challenge.expires_at <= now
            or challenge.failures >= 5
            or challenge.password_tag != user.get_session_auth_hash()
        ):
            return "cancelled"
        title = "Reset your CurbWatch password"
        body = f"Enter {reset_code(challenge)} in CurbWatch within 15 minutes of your request. Never share this code. Ignore this email if you did not request a reset."
    else:
        title, body = MESSAGES[item.event]
    if item.device_id:
        device = item.device
        session = device.session
        if (
            device.platform not in settings.PUSH_PLATFORMS
            or session.user_id != user.pk
            or session.expires_at <= now
            or session.password_tag != user.get_session_auth_hash()
        ):
            return "cancelled"
        push(device, title, body, item.id, preview=preview)
    elif "mail" in settings.DELIVERY_PROVIDERS:
        if send_mail(title, body, settings.DEFAULT_FROM_EMAIL, [user.email]) != 1:
            raise RuntimeError("Email not accepted")
    else:
        return "cancelled"
    return "sent"


def flush_deliveries(limit=30):
    counts = flush_signup_codes(limit)
    for _ in range(limit):
        with transaction.atomic():
            item = (
                Delivery.objects.select_for_update(skip_locked=True, of=("self",))
                .select_related("user", "challenge", "verification", "device__session")
                .filter(state="pending", due__lte=timezone.now())
                .order_by("due")
                .first()
            )
            if not item:
                break
            item.attempts += 1
            try:
                item.state = transmit(item)
            except InvalidDevice:
                PushDevice.objects.filter(pk=item.device_id, token=item.device.token).delete()
                counts["invalid device"] += 1
                continue
            except Exception as exc:
                # Never log a URL, recipient, token, reset secret or provider response.
                log.warning("Delivery %s failed (%s)", item.id, type(exc).__name__)
                if item.attempts >= 6:
                    item.state = "failed"
                else:
                    item.due = timezone.now() + timedelta(seconds=15 * 2**item.attempts)
            item.save(update_fields=["attempts", "state", "due"])
            counts[item.state] += 1
    return counts
