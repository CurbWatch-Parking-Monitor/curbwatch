"""All writers lock the involved accounts in ID order, then recheck the target.

Locking accounts also serializes the first request (no row yet), replacement
of a link and competing approvals of different requests under the same link.
"""

import secrets
from datetime import timedelta

from django.core.cache import cache
from django.db import IntegrityError, transaction
from django.db.models import Q
from django.utils import timezone
from django.utils.crypto import salted_hmac
from rest_framework.exceptions import APIException, NotFound, ValidationError

from ..auth import digest
from ..models import User
from .models import FriendBlock, FriendLink, FriendProfile, Friendship

LINK_LIFETIME = timedelta(hours=24)
REQUEST_LIFETIME = timedelta(days=7)
MAX_SENT = 25


class Conflict(APIException):
    status_code = 409

    def __init__(self, code, message):
        super().__init__({"code": code, "detail": message})


def _available(query):
    record = query.first()
    if record is None:
        raise NotFound()
    return record


def _lock_accounts(*ids):
    users = (
        User.objects.select_for_update(no_key=True)
        .filter(pk__in=ids, is_active=True)
        .order_by("pk")
        .values_list("pk", flat=True)
    )
    if set(users) != set(ids):
        raise NotFound()


def _blocked(a, b):
    return FriendBlock.objects.filter(
        Q(owner_id=a, target_id=b) | Q(owner_id=b, target_id=a)
    ).exists()


def _cooldown(sender, recipient):
    key = salted_hmac("friends-declined", f"{sender}:{recipient}").hexdigest()
    return f"friends:declined:{key}"


def _my_profile(actor):
    profile = FriendProfile.objects.filter(pk=actor).first()
    if not profile:
        raise Conflict("profile_required", "Choose a Friends handle first.")
    return profile


def _participants(actor):
    return Friendship.objects.filter(Q(sender_id=actor) | Q(recipient_id=actor))


def _live(query, now):
    return query.filter(
        Q(accepted_at__isnull=False)
        | (Q(expires_at__gt=now) & (Q(link=None) | Q(link__expires_at__gt=now)))
    )


def connections(actor):
    return (
        _live(_participants(actor), timezone.now())
        .filter(sender__user__is_active=True, recipient__user__is_active=True)
        .select_related("sender", "recipient")
    )


@transaction.atomic
def save_profile(actor, handle, display_name, allow_handle_requests):
    _lock_accounts(actor)
    profile = FriendProfile.objects.filter(pk=actor).first()
    if profile and profile.handle != handle:
        pending = _participants(actor).filter(accepted_at=None)
        if _live(pending, timezone.now()).exists():
            raise Conflict("pending_requests", "Resolve pending requests before changing handle.")
        # A preview of the previous identity must never resolve to the new one.
        FriendLink.objects.filter(owner_id=actor).delete()
    try:
        profile, _ = FriendProfile.objects.update_or_create(
            user_id=actor,
            defaults={
                "handle": handle,
                "display_name": display_name,
                "allow_handle_requests": allow_handle_requests,
            },
        )
    except IntegrityError as exc:
        if FriendProfile.objects.filter(handle=handle).exclude(pk=actor).exists():
            raise Conflict("handle_taken", "Choose a different handle.") from exc
        raise
    return profile


@transaction.atomic
def create_link(actor, replace_id=None):
    _lock_accounts(actor)
    _my_profile(actor)
    current = FriendLink.objects.filter(owner_id=actor).first()
    now = timezone.now()
    if replace_id and (not current or current.pk != replace_id or current.expires_at <= now):
        raise NotFound()
    if not replace_id and current and current.expires_at > now:
        raise Conflict("active_link", "Confirm replacement of the current link.")
    if current:
        current.delete()
    token = secrets.token_urlsafe(32)
    link = FriendLink.objects.create(
        owner_id=actor,
        digest=digest(token.encode()),
        created_at=now,
        expires_at=now + LINK_LIFETIME,
    )
    return link, token


@transaction.atomic
def revoke_link(actor, pk):
    _lock_accounts(actor)
    _available(FriendLink.objects.filter(owner_id=actor, pk=pk)).delete()


def _link(token):
    return _available(
        FriendLink.objects.select_related("owner").filter(
            digest=digest(token.encode()),
            owner__user__is_active=True,
            expires_at__gt=timezone.now(),
        )
    )


def preview(actor, token):
    link = _link(token)
    if link.owner_id == actor or _blocked(actor, link.owner_id):
        raise NotFound()
    return link


def _by_handle(handle):
    return _available(
        FriendProfile.objects.filter(
            handle=handle, allow_handle_requests=True, user__is_active=True
        )
    )


def _phrase(recipient):
    # The request UUID is the identifier. These words are only a visual check.
    colors = ("red", "blue", "green", "pink", "orange", "gold", "silver", "purple")
    things = ("umbrella", "bicycle", "comet", "lighthouse", "panda", "balloon", "train", "bus")
    while True:
        phrase = f"{secrets.choice(colors)} {secrets.choice(things)} {secrets.randbelow(10000):04d}"
        if not Friendship.objects.filter(recipient_id=recipient, phrase=phrase).exists():
            return phrase


@transaction.atomic
def send(actor, token=None, handle=None):
    target = _link(token).owner_id if token else _by_handle(handle).pk
    if target == actor:
        raise ValidationError({"detail": "You cannot add yourself."})
    _lock_accounts(actor, target)
    sender = _my_profile(actor)
    link = _link(token) if token else None
    recipient = link.owner if link else _by_handle(handle)
    if recipient.pk != target or _blocked(actor, target):
        raise NotFound()
    pair = Friendship.objects.filter(
        Q(sender_id=actor, recipient_id=target) | Q(sender_id=target, recipient_id=actor)
    )
    now = timezone.now()
    existing = _live(pair, now).select_related("sender", "recipient").first()
    if existing:
        # A crossed request always needs the separate recipient-only Accept action.
        return existing, False
    if cache.get(_cooldown(actor, target)):
        raise NotFound()
    if _live(sender.sent.filter(accepted_at=None), now).count() >= MAX_SENT:
        raise Conflict("pending_limit", "Cancel a sent request before sending another.")
    pair.delete()  # An expired request may remain until the next cleanup.
    return Friendship.objects.create(
        sender=sender,
        recipient=recipient,
        link=link,
        created_at=now,
        expires_at=link.expires_at if link else now + REQUEST_LIFETIME,
        phrase=_phrase(target),
    ), True


def _locked_pair(actor, pk):
    related = _participants(actor).filter(pk=pk)
    row = _available(related.only("sender_id", "recipient_id"))
    _lock_accounts(row.sender_id, row.recipient_id)
    # Re-read after waiting. A replacement request always has a different UUID.
    return _available(connections(actor).filter(pk=pk).select_for_update(of=("self",)))


@transaction.atomic
def accept(actor, pk, choices=None):
    row = _locked_pair(actor, pk)
    if actor != row.recipient_id or _blocked(row.sender_id, row.recipient_id):
        raise NotFound()
    if row.accepted_at:
        return row
    link_id = row.link_id
    row.accepted_at = timezone.now()
    if row.expires_at <= row.accepted_at:
        raise NotFound()
    row.expires_at = row.link_id = None
    row.phrase = ""
    row.save(update_fields=["accepted_at", "expires_at", "phrase", "link"])
    if choices is not None:
        from .sharing import change

        change(row, actor, choices)
    if link_id:
        # Detach the accepted pair first. Cascade only the remaining requests.
        FriendLink.objects.filter(pk=link_id, owner_id=actor).delete()
    return row


@transaction.atomic
def dismiss(actor, pk, *, decline):
    row = _locked_pair(actor, pk)
    if row.accepted_at or actor != (row.recipient_id if decline else row.sender_id):
        raise NotFound()
    if decline:
        cache.set(_cooldown(row.sender_id, actor), True, timeout=86400)
    row.delete()


@transaction.atomic
def remove(actor, pk):
    row = _locked_pair(actor, pk)
    if not row.accepted_at:
        raise NotFound()
    row.delete()


@transaction.atomic
def block(actor, connection_id):
    row = _locked_pair(actor, connection_id)
    other = row.sender if row.recipient_id == actor else row.recipient
    record = FriendBlock.objects.create(owner_id=actor, target=other)
    row.delete()
    return record


@transaction.atomic
def unblock(actor, pk):
    record = _available(FriendBlock.objects.filter(owner_id=actor, pk=pk))
    _lock_accounts(actor, record.target_id)
    FriendBlock.objects.filter(owner_id=actor, pk=pk).delete()


@transaction.atomic
def expire(now):
    # Serialize link cascades with sends and approvals. The next dispatch
    # picks up busy owners. Expired records are already hidden by _live.
    expired = FriendLink.objects.filter(expires_at__lte=now)
    owners = list(
        User.objects.filter(pk__in=expired.values("owner_id"))
        .select_for_update(skip_locked=True, no_key=True)
        .values_list("pk", flat=True)
    )
    expired.filter(owner_id__in=owners).delete()
    Friendship.objects.filter(link=None, expires_at__lte=now).delete()
