import uuid

from django.db import models
from django.db.models import F, Q
from django.db.models.functions import Greatest, Least, Lower
from django.utils import timezone


class FriendProfile(models.Model):
    user = models.OneToOneField("core.User", primary_key=True, on_delete=models.CASCADE)
    handle = models.CharField(max_length=24, unique=True)
    display_name = models.CharField(max_length=50, blank=True)
    allow_handle_requests = models.BooleanField(default=False)

    class Meta:
        constraints = [
            models.CheckConstraint(condition=Q(handle=Lower("handle")), name="friend_handle_lower")
        ]


class FriendLink(models.Model):
    """Only live links are kept. Deleting a link cancels its pending requests."""

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    owner = models.OneToOneField(FriendProfile, on_delete=models.CASCADE)
    digest = models.CharField(max_length=64, unique=True)
    created_at = models.DateTimeField(default=timezone.now)
    expires_at = models.DateTimeField(db_index=True)


class Friendship(models.Model):
    """One row for the pair. Acceptance preserves both the UUID and request direction."""

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    sender = models.ForeignKey(FriendProfile, on_delete=models.CASCADE, related_name="sent")
    recipient = models.ForeignKey(FriendProfile, on_delete=models.CASCADE, related_name="received")
    link = models.ForeignKey(FriendLink, on_delete=models.CASCADE, null=True)
    phrase = models.CharField(max_length=40, blank=True)
    created_at = models.DateTimeField(default=timezone.now)
    expires_at = models.DateTimeField(null=True, db_index=True)
    accepted_at = models.DateTimeField(null=True)

    class Meta:
        constraints = [
            models.CheckConstraint(condition=~Q(sender=F("recipient")), name="friend_not_self"),
            models.UniqueConstraint(
                Least("sender", "recipient"),
                Greatest("sender", "recipient"),
                name="friend_unique_pair",
            ),
            models.CheckConstraint(
                condition=(
                    Q(accepted_at__isnull=True, expires_at__isnull=False) & ~Q(phrase="")
                    | Q(accepted_at__isnull=False, expires_at=None, link=None, phrase="")
                ),
                name="friend_pending_or_accepted",
            ),
        ]


class FriendBlock(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    owner = models.ForeignKey(FriendProfile, on_delete=models.CASCADE, related_name="blocks")
    target = models.ForeignKey(FriendProfile, on_delete=models.CASCADE, related_name="blocked_by")
    created_at = models.DateTimeField(default=timezone.now)

    class Meta:
        constraints = [
            models.CheckConstraint(condition=~Q(owner=F("target")), name="friend_block_not_self"),
            models.UniqueConstraint(fields=["owner", "target"], name="friend_unique_block"),
        ]


class FriendSelection(models.Model):
    """Owner-only input shared by every Friends calculation."""

    user = models.OneToOneField("core.User", on_delete=models.CASCADE)
    vehicles = models.ManyToManyField("core.Vehicle", blank=True)
    excluded = models.ManyToManyField("core.Ticket", blank=True)
    equipped = models.CharField(max_length=32, blank=True)
    updated_at = models.DateTimeField(auto_now=True)


class FriendSharing(models.Model):
    friendship = models.ForeignKey(Friendship, on_delete=models.CASCADE, related_name="sharing")
    owner = models.ForeignKey(FriendProfile, on_delete=models.CASCADE)
    metrics = models.JSONField(default=list)
    history = models.BooleanField(default=False)
    boards = models.JSONField(default=list)
    extra_badges = models.JSONField(default=list)
    updated_at = models.DateTimeField(auto_now=True)
    cursor = models.JSONField(default=dict)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["friendship", "owner"], name="friend_sharing_owner")
        ]

    @property
    def viewer_id(self):
        row = self.friendship
        return row.recipient_id if self.owner_id == row.sender_id else row.sender_id


class FriendMute(models.Model):
    friendship = models.ForeignKey(Friendship, on_delete=models.CASCADE)
    viewer = models.ForeignKey(FriendProfile, on_delete=models.CASCADE)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["friendship", "viewer"], name="friend_mute_viewer")
        ]


class FriendEvent(models.Model):
    """One delivery to one consenting audience. No copied ticket or identity details."""

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    share = models.ForeignKey(FriendSharing, on_delete=models.CASCADE, related_name="events")
    key = models.CharField(max_length=128)
    kind = models.CharField(max_length=16)
    value = models.CharField(max_length=80, blank=True)
    ticket = models.ForeignKey("core.Ticket", on_delete=models.CASCADE, null=True)
    created_at = models.DateTimeField(default=timezone.now, db_index=True)
    reaction = models.CharField(max_length=12, blank=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["share", "key"], name="friend_event_delivery")
        ]


from . import group_models, receipt_models, social_push_models  # noqa: E402,F401
from .coverage import MonitoringSpan  # noqa: E402,F401
