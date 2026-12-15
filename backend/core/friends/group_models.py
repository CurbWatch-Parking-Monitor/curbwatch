"""Social audiences are scoped to individual acceptances, never account pairs."""

import uuid

from django.db import models
from django.db.models import Q
from django.db.models.signals import post_delete, post_save
from django.dispatch import receiver
from django.utils import timezone


class FriendGroup(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    owner = models.ForeignKey("core.FriendProfile", on_delete=models.CASCADE)
    name = models.CharField(max_length=50)
    revision = models.UUIDField(default=uuid.uuid4, editable=False)
    created_at = models.DateTimeField(default=timezone.now)


class GroupMember(models.Model):
    """A pending invite and a membership use the same, never-reused UUID."""

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    group = models.ForeignKey(FriendGroup, on_delete=models.CASCADE, related_name="members")
    profile = models.ForeignKey("core.FriendProfile", on_delete=models.CASCADE)
    # Null only for the group owner. Unfriending the owner revokes membership.
    friendship = models.ForeignKey("core.Friendship", null=True, on_delete=models.CASCADE)
    created_at = models.DateTimeField(default=timezone.now)
    joined_at = models.DateTimeField(null=True)
    metrics = models.JSONField(default=list)
    history = models.BooleanField(default=False)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["group", "profile"], name="friend_group_member")
        ]


@receiver(post_delete, sender=GroupMember)
@receiver(post_save, sender=GroupMember)
def refresh_audience(sender, instance, **kwargs):
    # A join followed by departure must never revive an earlier export approval.
    if instance.joined_at:
        FriendGroup.objects.filter(pk=instance.group_id).update(revision=uuid.uuid4())


class Challenge(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    owner = models.ForeignKey("core.FriendProfile", on_delete=models.CASCADE)
    group = models.ForeignKey(FriendGroup, null=True, on_delete=models.CASCADE)
    friendship = models.ForeignKey("core.Friendship", null=True, on_delete=models.CASCADE)
    start = models.DateField()
    end = models.DateField()

    class Meta:
        constraints = [
            models.CheckConstraint(
                condition=Q(group__isnull=False, friendship=None)
                | Q(group=None, friendship__isnull=False),
                name="friend_challenge_one_audience",
            )
        ]


class Contestant(models.Model):
    challenge = models.ForeignKey(Challenge, on_delete=models.CASCADE, related_name="contestants")
    profile = models.ForeignKey("core.FriendProfile", on_delete=models.CASCADE)
    membership = models.ForeignKey(GroupMember, null=True, on_delete=models.CASCADE)
    joined_at = models.DateTimeField(null=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["challenge", "profile"], name="friend_contestant")
        ]


class BuddyTimer(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    stay = models.OneToOneField("core.Stay", on_delete=models.CASCADE)
    friendship = models.ForeignKey("core.Friendship", on_delete=models.CASCADE)
    ends_at = models.DateTimeField(db_index=True)
    accepted_at = models.DateTimeField(null=True)
    minutes = models.PositiveSmallIntegerField(null=True)
