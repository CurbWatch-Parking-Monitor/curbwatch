"""A generic activity alert with separate consent for each push registration."""

from datetime import timedelta

from django.conf import settings
from django.db import transaction
from django.urls import path
from django.utils import timezone
from drf_spectacular.utils import extend_schema
from rest_framework import serializers
from rest_framework.exceptions import ValidationError
from rest_framework.response import Response

from .. import delivery
from ..models import Delivery, PushDevice
from . import feed, service
from .social_push_models import FriendPushReceipt, FriendPushSubscription, fingerprint

EVENT = "friend_activity"


class ActivityPushStatus(serializers.Serializer):
    subscribed = serializers.BooleanField()


def _device(request, *, lock=False):
    rows = PushDevice.objects.filter(
        session=request.auth, session__user=request.user, session__expires_at__gt=timezone.now()
    )
    if lock:
        rows = rows.select_for_update(of=("self",))
    return rows.first()


def _current(subscription, viewer):
    device = subscription.device
    session = device.session
    user = session.user
    return (
        user.is_active
        and user.pk == viewer
        and session.expires_at > timezone.now()
        and session.password_tag == user.get_session_auth_hash()
        and device.platform in settings.PUSH_PLATFORMS
        and fingerprint(device) == subscription.registration
    )


@transaction.atomic
def enqueue(event):
    """Record the alert in the same transaction as its newly published feed item."""
    viewer = event.share.viewer_id
    recipients = list(
        FriendPushSubscription.objects.filter(
            device__session__user_id=viewer,
            device__platform__in=settings.PUSH_PLATFORMS,
            created_at__lte=event.created_at,
        )
        .select_related("device__session__user")
        .select_for_update(of=("self",))
        .order_by("pk")
    )
    if not recipients or not feed.audience(viewer, False).filter(pk=event.pk).exists():
        return
    for subscription in recipients:
        if not _current(subscription, viewer):
            continue
        if FriendPushReceipt.objects.filter(subscription=subscription, event=event).exists():
            continue
        item = Delivery.objects.create(user_id=viewer, device=subscription.device, event=EVENT)
        FriendPushReceipt.objects.create(delivery=item, subscription=subscription, event=event)


@transaction.atomic
def transmit_activity(item):
    # A revoked event or subscription cascades the authorization record. The
    # original outbox entry must never fall through to ordinary mail delivery.
    receipt = (
        FriendPushReceipt.objects.filter(
            delivery=item,
            subscription__device_id=item.device_id,
            event__created_at__gte=timezone.now() - timedelta(hours=24),
        )
        .select_related("subscription__device__session__user")
        .select_for_update(skip_locked=True, of=("self", "subscription", "subscription__device"))
        .first()
    )
    if not receipt or not _current(receipt.subscription, item.user_id):
        return "cancelled"
    event = feed.audience(item.user_id, False).filter(pk=receipt.event_id).first()
    if (
        not event
        or event.created_at < receipt.subscription.created_at
        or not feed.visible(event, {})
    ):
        return "cancelled"
    delivery.push(
        receipt.subscription.device,
        "CurbWatch",
        "You have a new Friends update.",
        item.id,
        destination="friends",
    )
    return "sent"


class PushActions:
    @extend_schema(responses=ActivityPushStatus)
    def activity_push(self, request):
        device = _device(request)
        subscribed = (
            device is not None
            and FriendPushSubscription.objects.filter(
                device=device, registration=fingerprint(device)
            ).exists()
        )
        return Response({"subscribed": subscribed})

    @extend_schema(request=None, responses={204: None})
    @transaction.atomic
    def subscribe_activity(self, request):
        if request.data:
            raise ValidationError("Subscribe this device with an empty request.")
        device = _device(request, lock=True)
        if not device or device.platform not in settings.PUSH_PLATFORMS:
            raise service.Conflict("device_required", "Register a supported push device first.")
        registration = fingerprint(device)
        FriendPushSubscription.objects.filter(device=device).exclude(
            registration=registration
        ).delete()
        FriendPushSubscription.objects.get_or_create(device=device, registration=registration)
        return Response(status=204)

    @extend_schema(request=None, responses={204: None})
    @transaction.atomic
    def unsubscribe_activity(self, request):
        device = _device(request, lock=True)
        if device:
            FriendPushSubscription.objects.filter(device=device).delete()
        return Response(status=204)


def routes(view):
    return [
        path(
            "feed/push/",
            view.as_view(
                {
                    "get": "activity_push",
                    "post": "subscribe_activity",
                    "delete": "unsubscribe_activity",
                }
            ),
        )
    ]
