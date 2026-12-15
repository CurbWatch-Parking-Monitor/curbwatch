"""Browser notification transport. Only the delivery worker has a signing key."""

import base64
import json
import re
from datetime import timedelta
from urllib.parse import urlsplit

import requests
from cryptography.hazmat.primitives.asymmetric.ec import SECP256R1, EllipticCurvePublicKey
from django.conf import settings
from django.db import transaction
from django.utils import timezone
from pywebpush import WebPushException, webpush
from rest_framework import serializers

from .models import ParkingReminder

MESSAGES = {
    "rise": "Ticket activity usually picks up in 15 minutes.",
    "ending": "Your parking time ends in 15 minutes.",
    "ended": "Your parking time is up.",
}


def validate_subscription(value):
    # Never forward an arbitrary user-supplied URL or follow a provider redirect.
    try:
        endpoint = value["endpoint"]
        url = urlsplit(endpoint)
        if (
            not re.fullmatch(r"https://[a-z0-9.-]+/[A-Za-z0-9_%:./=+~-]+", endpoint)
            or len(endpoint) > 2048
        ):
            raise ValueError
        if url.netloc not in {
            "fcm.googleapis.com",
            "updates.push.services.mozilla.com",
            "web.push.apple.com",
        } and not re.fullmatch(r"[a-z0-9-]+\.notify\.windows\.com", url.netloc):
            raise ValueError
        keys = {}
        for name, size in [("auth", 16), ("p256dh", 65)]:
            key = value["keys"][name]
            if not re.fullmatch(r"[\w-]{20,90}={0,2}", key, re.ASCII):
                raise ValueError
            raw = base64.urlsafe_b64decode(key + "===")
            if len(raw) != size:
                raise ValueError
            if name == "p256dh":
                EllipticCurvePublicKey.from_encoded_point(SECP256R1(), raw)
            keys[name] = key.rstrip("=")
    except (TypeError, AttributeError, KeyError, ValueError):
        raise serializers.ValidationError("Invalid or unsupported push subscription.") from None
    return {"endpoint": endpoint, "keys": keys}


class PushTransport(requests.Session):
    def request(self, method, url, **kwargs):
        return super().request(method, url, **{**kwargs, "allow_redirects": False})


def send(subscription, title, body, tag, page, *, kind=None):
    payload = dict(title=title, body=body, tag=tag, page=page)
    if page == "parked" and kind in MESSAGES:
        payload["kind"] = kind
    try:
        with PushTransport() as transport:
            response = webpush(
                subscription_info=validate_subscription(subscription),
                data=json.dumps(payload),
                vapid_private_key=settings.WEB_PUSH_PRIVATE_KEY,
                vapid_claims={"sub": settings.WEB_PUSH_SUBJECT},
                ttl=120 if page == "parked" else 3600,
                timeout=6,
                requests_session=transport,
            )
            if not 200 <= response.status_code < 300:
                raise ValueError("Push service refused delivery")
    except WebPushException as exc:
        if exc.response is not None and exc.response.status_code in (404, 410):
            return False
        raise
    return True


def flush_reminders():
    now = timezone.now()
    ParkingReminder.objects.filter(due__lt=now - timedelta(minutes=2)).delete()
    for _ in range(20):
        with transaction.atomic():
            job = (
                ParkingReminder.objects.select_for_update(skip_locked=True)
                .filter(due__lte=now)
                .order_by("due")
                .first()
            )
            if not job:
                return
            try:
                if settings.WEB_PUSH_PRIVATE_KEY:
                    send(
                        job.subscription,
                        "CurbWatch",
                        MESSAGES[job.event],
                        f"parking-{job.pk}",
                        "parked",
                        kind=job.event,
                    )
            except Exception:
                if job.attempts < 2:
                    job.attempts += 1
                    job.due = now + timedelta(seconds=15)
                    job.save()
                    continue
            job.delete()
