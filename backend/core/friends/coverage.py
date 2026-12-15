"""Continuous observation intervals, never inferred from a vehicle's creation time."""

from datetime import timedelta
from zoneinfo import ZoneInfo

from django.db import models, transaction
from django.db.models import F, Q
from django.utils import timezone

from ..providers.new_york_city import CODE as NYC

DAY = timedelta(days=1)


class MonitoringSpan(models.Model):
    vehicle = models.ForeignKey("core.Vehicle", on_delete=models.CASCADE)
    started_at = models.DateTimeField()
    through = models.DateTimeField()
    closed = models.BooleanField(default=False)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["vehicle"], condition=Q(closed=False), name="friend_one_active_span"
            ),
            models.CheckConstraint(
                condition=Q(through__gte=F("started_at")), name="friend_span_chronological"
            ),
        ]


def _tolerance(vehicle):
    # NYC may legitimately go a week without a new release or a full lookup.
    return timedelta(days=8) if vehicle.city_id == NYC else timedelta(hours=2)


@transaction.atomic
def record_check(vehicle, now, *, success=True):
    """Called by the claim holder. Retries cannot extend or break a newer observation."""
    span = MonitoringSpan.objects.select_for_update().filter(vehicle=vehicle, closed=False).first()
    if span and now < span.through:
        return
    if span and (not success or now - span.through > _tolerance(vehicle)):
        span.closed = True
        span.save(update_fields=["closed"])
        span = None
    if not success:
        return
    if span is None:
        MonitoringSpan.objects.create(vehicle=vehicle, started_at=now, through=now)
    elif span.through < now:
        span.through = now
        span.save(update_fields=["through"])


def _intersection(left, right):
    """Both inputs are sorted and non-overlapping. Never join across an outage."""
    result = []
    i = j = 0
    while i < len(left) and j < len(right):
        first = max(left[i][0], right[j][0])
        last = min(left[i][1], right[j][1])
        if first <= last:
            result.append((first, last))
        if left[i][1] <= right[j][1]:
            i += 1
        else:
            j += 1
    return result


def observations(vehicles):
    """Intersection of the days observed for every selected vehicle, plus the baseline and release limit."""
    rows = {v.pk: [] for v in vehicles}
    now = timezone.now()
    for span in MonitoringSpan.objects.filter(vehicle_id__in=rows).order_by("started_at"):
        rows[span.vehicle_id].append(span)
    first = None
    common = None
    release = None
    for vehicle in vehicles:
        zone = ZoneInfo(vehicle.city.timezone)
        spans = []
        source = vehicle.source_updated_at
        if source:
            source = source.astimezone(zone).date()
            release = min(source, release) if release else source
        for span in rows[vehicle.pk]:
            since = span.started_at.astimezone(zone).date()
            first = since if first is None else min(first, since)
            last = span.through.astimezone(zone).date()
            # A failure or missed check can compromise the day of the last lookup.
            # End that run before the interrupted day, including outages within a day.
            stale_today = last == now.astimezone(zone).date() and (
                vehicle.failures or now - span.through > _tolerance(vehicle)
            )
            if span.closed or stale_today:
                last -= DAY
            if source:
                last = min(last, source)
            if since <= last:
                spans.append((since, last))
        common = spans if common is None else _intersection(common, spans)
    return common or [], first, release
