"""Receipt images and ticket data are never persisted here."""

from django.db import models


class ReceiptConsent(models.Model):
    member = models.ForeignKey("core.GroupMember", on_delete=models.CASCADE)
    year = models.PositiveSmallIntegerField()

    # Attribution and export are independent grants. Neither can extend
    # beyond the audience and consent revisions the contributor reviewed.
    audience = models.CharField(max_length=64)
    show_handle = models.BooleanField(default=False)
    show_percentage = models.BooleanField(default=False)
    attribution_revision = models.UUIDField(null=True, editable=False)
    approved_version = models.CharField(max_length=64, blank=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["member", "year"], name="one_receipt_consent")
        ]
