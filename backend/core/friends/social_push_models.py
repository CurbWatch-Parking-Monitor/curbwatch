"""Bind each social push to the exact device registration and event it needs."""

from django.db import models
from django.db.models.signals import post_save
from django.dispatch import receiver
from django.utils import timezone
from django.utils.crypto import salted_hmac


def fingerprint(device):
    binding = f"{device.session_id}:{device.platform}:{device.token}"
    return salted_hmac("friend-push", binding, algorithm="sha256").hexdigest()


class FriendPushSubscription(models.Model):
    device = models.OneToOneField("core.PushDevice", on_delete=models.CASCADE)
    registration = models.CharField(max_length=64)
    created_at = models.DateTimeField(default=timezone.now)


class FriendPushReceipt(models.Model):
    delivery = models.OneToOneField("core.Delivery", on_delete=models.CASCADE, primary_key=True)
    subscription = models.ForeignKey(FriendPushSubscription, on_delete=models.CASCADE)
    event = models.ForeignKey("core.FriendEvent", on_delete=models.CASCADE)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["subscription", "event"], name="one_friend_push")
        ]


@receiver(post_save, sender="core.PushDevice")
def forget_replaced_registration(sender, instance, created, raw, **kwargs):
    if not raw and not created:
        FriendPushSubscription.objects.filter(device=instance).exclude(
            registration=fingerprint(instance)
        ).delete()


@receiver(post_save, sender="core.FriendEvent")
def queue_social_alert(sender, instance, created, raw, **kwargs):
    if created and not raw:
        from .social_push import enqueue

        enqueue(instance)
