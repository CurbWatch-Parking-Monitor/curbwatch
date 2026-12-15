"""Developer access is independent of native login sessions and local garages."""

import uuid

from django.db import models
from django.db.models.signals import pre_delete
from django.dispatch import receiver
from django.utils import timezone


class DeveloperKey(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4)
    user = models.ForeignKey("core.User", on_delete=models.CASCADE)
    digest = models.CharField(unique=True, max_length=64)
    prefix = models.CharField(max_length=12)
    password_tag = models.CharField(max_length=64)
    created = models.DateTimeField(auto_now_add=True)
    last_used = models.DateTimeField(null=True)
    revoked = models.DateTimeField(null=True)
    scopes = models.JSONField(default=list)
    vehicles = models.ManyToManyField("core.Vehicle")

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["user"], condition=models.Q(revoked=None), name="active_developer_key"
            )
        ]

    @property
    def active(self):
        return (
            not self.revoked
            and self.user.is_active
            and self.password_tag == self.user.get_session_auth_hash()
        )


class DeveloperPlan(models.Model):
    user = models.OneToOneField("core.User", on_delete=models.CASCADE)
    name = models.CharField(max_length=40, default="Free")
    requests_per_second = models.PositiveIntegerField(default=1)
    monthly_reads = models.PositiveIntegerField(default=100)
    monthly_checks = models.PositiveIntegerField(default=5)
    webhook_destinations = models.PositiveSmallIntegerField(default=1)


class Usage(models.Model):
    user = models.ForeignKey("core.User", on_delete=models.CASCADE)
    month = models.DateField()
    reads = models.PositiveIntegerField(default=0)
    checks = models.PositiveIntegerField(default=0)
    pending = models.PositiveIntegerField(default=0)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["user", "month"], name="developer_month")]


class AgentGrant(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4)
    key = models.ForeignKey(DeveloperKey, on_delete=models.CASCADE)
    client = models.CharField(max_length=160)
    label = models.CharField(max_length=200)
    scopes = models.JSONField()
    vehicles = models.ManyToManyField("core.Vehicle")
    created = models.DateTimeField(auto_now_add=True)
    revoked = models.DateTimeField(null=True)
    # Single-use code, then a rotating token pair. Store only digests.
    code = models.CharField(max_length=64, unique=True, null=True)
    params = models.JSONField(default=dict)
    access = models.CharField(max_length=64, unique=True, null=True)
    refresh = models.CharField(max_length=64, unique=True, null=True)
    expires = models.DateTimeField()
    refresh_expires = models.DateTimeField(null=True)


class RequestedCheck(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4)
    usage = models.ForeignKey(Usage, on_delete=models.CASCADE)
    key = models.ForeignKey(DeveloperKey, on_delete=models.CASCADE)
    agent = models.ForeignKey(AgentGrant, null=True, on_delete=models.CASCADE)
    vehicle = models.ForeignKey("core.Vehicle", null=True, on_delete=models.SET_NULL)
    fingerprint = models.CharField(max_length=64, db_index=True)
    created = models.DateTimeField(default=timezone.now, db_index=True)
    state = models.CharField(max_length=20, default="queued")
    finished = models.DateTimeField(null=True)
    result = models.JSONField(default=dict)
    previous_due = models.DateTimeField()

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["vehicle"], condition=models.Q(finished=None), name="one_requested_check"
            )
        ]


class Webhook(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4)
    key = models.ForeignKey(DeveloperKey, on_delete=models.CASCADE)
    vehicles = models.ManyToManyField("core.Vehicle")
    events = models.JSONField()
    destination = models.URLField(max_length=2048)
    secret = models.BinaryField()
    verified = models.BooleanField(default=False)
    paused = models.BooleanField(default=False)


class HookDelivery(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4)
    hook = models.ForeignKey(Webhook, on_delete=models.CASCADE)
    vehicle = models.ForeignKey("core.Vehicle", null=True, on_delete=models.CASCADE)
    event = models.CharField(max_length=40)
    resource = models.UUIDField(null=True)
    created = models.DateTimeField(default=timezone.now)
    due = models.DateTimeField(default=timezone.now, db_index=True)
    attempts = models.PositiveSmallIntegerField(default=0)
    state = models.CharField(max_length=16, default="pending")
    status = models.PositiveSmallIntegerField(null=True)


class AgentClient(models.Model):
    id = models.CharField(primary_key=True, max_length=160)
    metadata = models.BinaryField()
    created = models.DateTimeField(auto_now_add=True)


@receiver(pre_delete, sender="core.Vehicle")
def forget_results(sender, instance, **kwargs):
    sender.objects.select_for_update().only("pk").get(pk=instance.pk)
    clear_vehicle_results(instance)


def clear_vehicle_results(instance):
    # Retain the attempt count for the daily budget, never the ticket snapshot.
    from .checks import finish

    jobs = RequestedCheck.objects.filter(vehicle=instance)
    for job_id in jobs.filter(finished=None).values_list("pk", flat=True):
        finish(job_id, "cancelled")
    jobs.update(result={})
