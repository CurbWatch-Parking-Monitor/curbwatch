"""Account-wide registration limits and staff review of unusual plate activity."""

from datetime import timedelta
from math import ceil

from django.db import transaction
from django.db.models import Count, Q
from django.utils import timezone
from django.utils.crypto import salted_hmac
from rest_framework.exceptions import APIException

from .models import GarageCar, PlateActivity, PlateReview, User, Vehicle

ACTIVE_LIMIT = 5
HOUR = timedelta(hours=1)
DAY = timedelta(days=1)
ADD_LIMITS = ((3, HOUR), (5, DAY))
REVIEW_RETENTION = timedelta(days=30)
Kind = PlateActivity.Kind
Reason = PlateReview.Reason


class GarageFull(APIException):
    status_code = 409
    default_detail = {
        "code": "garage_capacity",
        "detail": (
            "Your garage holds five vehicles. Remove a vehicle to save another. "
            "Manage monitoring separately in Settings."
        ),
    }


class RegistrationLimit(APIException):
    status_code = 409

    def __init__(self, wait=None):
        if wait is None:
            super().__init__(
                {
                    "code": "plate_capacity",
                    "detail": (
                        f"You can monitor up to {ACTIVE_LIMIT} plates. To free a spot, stop monitoring "
                        "one plate in every city under Settings → Ticket monitoring."
                    ),
                }
            )
        else:
            self.status_code = 429
            self.wait = wait
            minutes = ceil(wait / 60)
            delay = "1 minute" if minutes == 1 else f"{minutes} minutes"
            if minutes >= 60:
                hours, remainder = divmod(minutes, 60)
                delay = f"{hours} hr" + (f" {remainder} min" if remainder else "")
            super().__init__(
                {
                    "code": "plate_add_limit",
                    "detail": f"Plate addition limit reached. Try again in {delay}.",
                }
            )


def lock_account(user):
    # Call inside the same transaction as the registration change. Serializing by
    # account handles both an empty garage and different plates arriving concurrently.
    User.objects.select_for_update(no_key=True).only("pk").get(pk=user.pk)


def _recent(user, now):
    return PlateActivity.objects.filter(user=user, occurred_at__gt=now - DAY)


def _record(user, kind, now, plate=None):
    # A keyed, account-specific value allows counting distinct plates within one
    # day without making a searchable list of plates or retaining ticket details.
    digest = (
        salted_hmac(f"plate-activity:{user.pk}", plate, algorithm="sha256").hexdigest()
        if plate
        else ""
    )
    recent = _recent(user, now)
    if kind == Kind.LOOKUP and recent.filter(kind=kind, digest=digest).update(occurred_at=now):
        return
    PlateActivity.objects.create(user=user, kind=kind, occurred_at=now, digest=digest)
    counts = recent.aggregate(
        additions=Count("pk", filter=Q(kind=Kind.ADD)),
        stops=Count("pk", filter=Q(kind=Kind.STOP)),
        distinct_added=Count("digest", distinct=True, filter=Q(kind=Kind.ADD)),
        distinct_checked=Count("digest", distinct=True, filter=Q(kind=Kind.LOOKUP)),
    )
    reasons = []
    if kind == Kind.LOOKUP and counts["distinct_checked"] >= 8:
        reasons.append(Reason.LOOKUPS)
    if kind == Kind.ADD and counts["distinct_added"] >= 5:
        reasons.append(Reason.ADDITIONS)
    if kind in (Kind.ADD, Kind.STOP) and min(counts["additions"], counts["stops"]) >= 3:
        reasons.append(Reason.CHURN)
    for reason in reasons:
        PlateReview.objects.update_or_create(
            user=user, reason=reason, defaults=dict(counts, flagged_at=now, reviewed_at=None)
        )


def check_garage_capacity(user, plate):
    # Call under the account lock. Garage entries and monitors have separate lifetimes.
    cars = GarageCar.objects.filter(user=user)
    if not cars.filter(plate=plate).exists() and cars.count() >= ACTIVE_LIMIT:
        raise GarageFull()


def needs_slot(user, plate, state, *, replacing=None):
    """Check capacity under the account lock, including a staff correction in place."""
    lock_account(user)
    active = Vehicle.objects.filter(user=user)
    if active.filter(plate=plate, state=state).exists():
        return False
    if replacing:
        active = active.exclude(pk=replacing)
    if active.order_by().values("plate", "state").distinct().count() >= ACTIVE_LIMIT:
        raise RegistrationLimit()
    return True


def start_registration(user, plate, state):
    """Reserve a slot before creating any city rows. Roll back with a failed save."""
    if not needs_slot(user, plate, state):
        return
    now = timezone.now()
    times = list(
        _recent(user, now)
        .filter(kind=Kind.ADD)
        .order_by("-occurred_at")
        .values_list("occurred_at", flat=True)
    )
    # Both windows must have room. Deleting a registration never refunds its start.
    available = max(
        (times[limit - 1] + window for limit, window in ADD_LIMITS if len(times) >= limit),
        default=now,
    )
    if available > now:
        raise RegistrationLimit(ceil((available - now).total_seconds()))
    _record(user, Kind.ADD, now, plate)


def stopped_registration(user, plate, state):
    if not Vehicle.objects.filter(user=user, plate=plate, state=state).exists():
        _record(user, Kind.STOP, timezone.now())


@transaction.atomic
def note_lookup(user, plate):
    # Only for one-off searches. Release the account lock before any provider I/O.
    lock_account(user)
    if not Vehicle.objects.filter(user=user, plate=plate).exists():
        _record(user, Kind.LOOKUP, timezone.now(), plate)


def expire(now):
    PlateActivity.objects.filter(occurred_at__lte=now - DAY).delete()
    PlateReview.objects.filter(flagged_at__lte=now - REVIEW_RETENTION).delete()
