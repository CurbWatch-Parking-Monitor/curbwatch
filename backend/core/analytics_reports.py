"""Live reports over retained client observations. Only aggregates leave this module."""

from datetime import UTC, datetime, time, timedelta
from itertools import accumulate

from django.contrib.postgres.aggregates import ArrayAgg
from django.core.exceptions import PermissionDenied
from django.db.models import Count, Q
from django.db.models.fields.json import KT
from django.db.models.functions import TruncDate
from django.utils import timezone

from .analytics_catalog import client_schema
from .models import AnalyticsEvent, User

PERIODS = (7, 14, 30)
WINDOWS = (1, 7, 30)
SURFACES = ("ios", "web", "pwa")
PARKING_PATH = ("session_started", "street_selected", "activity_viewed", "parking_choice")

# Only foreground starts and deliberate interactions count toward active use.
# A reminder can also be scheduled or displayed with no user interaction.
ACTIVE = Q(
    name__in=(
        "session_started",
        "coverage_checked",
        "street_search_completed",
        "street_selected",
        "activity_viewed",
        "history_explored",
        "duration_selected",
        "parking_choice",
        "reminder_follow_up",
        "vehicles_opened",
        "vehicle_add_started",
        "plate_scan_finished",
        "registration_entered",
        "refresh_requested",
        "ticket_history_viewed",
        "ticket_opened",
        "portal_opened",
        "permission_result",
        "alert_opened",
        "preference_changed",
        "plan_previewed",
    )
) | Q(name="reminder_observed", data__phase="opened")


def can_view(staff):
    return (
        staff.is_active
        and staff.is_staff
        and staff.has_perms(("core.view_analyticsreport", "core.view_user"))
    )


def active_series(active, dates, coverage):
    """Count the union of accounts in each trailing window, including pre-chart dates."""
    # Each account contributes once to the union of its overlapping active
    # intervals. Stream at most 59 distinct dates per account, without IDs.
    day = TruncDate("occurred_at", tzinfo=UTC)
    observations = (
        active.values("subject_id")
        .annotate(dates=ArrayAgg(day, distinct=True, order_by=day))
        .values_list("dates", flat=True)
    )
    changes = {size: [0] * (len(dates) + 1) for size in WINDOWS}
    for observed in observations.iterator(chunk_size=500):
        for size, delta in changes.items():
            end = 0
            for date in observed:
                offset = (date - dates[0]).days
                start, stop = max(offset, end), min(len(dates), offset + size)
                if start < stop:
                    delta[start] += 1
                    delta[stop] -= 1
                    end = stop

    series = {}
    for size, delta in changes.items():
        values, states = [], []
        for i, count in enumerate(accumulate(delta[:-1])):
            if not coverage or dates[i] < coverage:
                state = "unavailable"
            elif dates[i] == dates[-1] or dates[i] - timedelta(days=size - 1) < coverage:
                state = "partial"
            else:
                state = "ok"
            values.append(None if state == "unavailable" else count)
            states.append(state)
        series[f"active_{size}d"] = {"unit": "accounts", "values": values, "states": states}
    return series


def breakdown(events, field, *, volume=False):
    counts = {"accounts": Count("subject", distinct=True)}
    if volume:
        counts["events"] = Count("*")
    groups = (
        events.values(field)
        .annotate(**counts)
        .order_by("-events" if volume else "-accounts", field)
    )
    rows = [
        {"key": g[field], "value": g["accounts"]} | ({"events": g["events"]} if volume else {})
        for g in groups
    ]
    return {"unit": "accounts", "rows": rows}


def parking_journey(events, start, now):
    """Group closed opening dates by the last step reached in sequence in 30 minutes."""
    midnight = datetime.combine(now.date(), time.min, UTC)
    window = timedelta(minutes=30)
    sessions = (
        events.filter(name__in=PARKING_PATH, occurred_at__lt=midnight + window)
        .values("subject_id", "session_key")
        .annotate(
            names=ArrayAgg("name", order_by="sequence"),
            times=ArrayAgg("occurred_at", order_by="sequence"),
        )
        .values("names", "times")
    )
    exits = [0] * len(PARKING_PATH)
    for row in sessions.iterator(chunk_size=500):
        reached = 0
        last = opened = None
        for name, stamp in zip(row["names"], row["times"], strict=True):
            if name != PARKING_PATH[reached]:
                continue
            if reached == 0:
                if stamp >= midnight or stamp + window > now:
                    break
                opened = stamp
            elif not last <= stamp <= opened + window:
                continue
            last = stamp
            reached += 1
            if reached == len(PARKING_PATH):
                break
        if reached:
            exits[reached - 1] += 1

    if not any(exits):
        return None
    return {
        "unit": "sessions",
        "cohort_start": start.date().isoformat(),
        "cohort_end": (now.date() - timedelta(days=1)).isoformat(),
        "steps": [
            {"key": key, "value": sum(exits[i:])}
            for i, key in enumerate(("opened", "selected", "viewed", "parked"))
        ],
    }


def summary(*, staff, days=14, now=None):
    if not can_view(staff):
        raise PermissionDenied
    if not isinstance(days, int) or days not in PERIODS:
        raise ValueError("Unsupported analytics period")
    now = (now or timezone.now()).astimezone(UTC)
    start = datetime.combine(now.date() - timedelta(days=days - 1), time.min, UTC)
    dates = [(start + timedelta(days=i)).date() for i in range(days)]
    schema = client_schema()["$defs"]
    events = AnalyticsEvent.objects.filter(
        version=1,
        name__in=[b["properties"]["event_name"]["const"] for b in schema["event"]["oneOf"]],
        surface__in=SURFACES,
        subject__user__is_active=True,
        subject__user__is_staff=False,
        occurred_at__lte=now,
        received_at__lte=now,
    )
    # No historical backfill. Never paint the dates before the first retained
    # observation as measured zeroes.
    earliest = events.order_by("occurred_at").values_list("occurred_at", flat=True).first()
    current = events.filter(occurred_at__gte=start)
    active = events.filter(ACTIVE, occurred_at__gte=start - timedelta(days=max(WINDOWS) - 1))
    coverage = earliest.date() if earliest else None
    series = active_series(active, dates, coverage)
    # Account creation is a server record, independent of client uploads.
    signups = dict(
        User.objects.filter(
            is_active=True, is_staff=False, date_joined__gte=start, date_joined__lte=now
        )
        .values_list(TruncDate("date_joined", tzinfo=UTC))
        .annotate(count=Count("*"))
    )
    volumes = {
        row["day"]: row
        for row in current.values(day=TruncDate("occurred_at", tzinfo=UTC)).annotate(
            events=Count("*"), starts=Count("id", filter=Q(name="session_started"))
        )
    }
    period_active = current.filter(ACTIVE)
    totals = {
        "signups": sum(signups.values()),
        "active": period_active.values("subject_id").distinct().count(),
        "starts": sum(row["starts"] for row in volumes.values()),
        "events": sum(row["events"] for row in volumes.values()),
    }
    daily = []
    for day in dates:
        empty = 0 if coverage and day >= coverage else None
        volume = volumes.get(day, {})
        daily.append(
            {
                "signups": signups.get(day, 0),
                "starts": volume.get("starts", empty),
                "events": volume.get("events", empty),
            }
        )
    breakdowns = {
        "events_by_name": breakdown(current, "name", volume=True),
        "active_by_surface": breakdown(period_active, "surface"),
    }
    if staff.has_perm("core.view_city"):
        cities = [code for code in schema["city"]["enum"] if code != "undisclosed"]
        viewed = current.filter(name="activity_viewed").annotate(city=KT("data__city"))
        breakdowns["activity_by_city"] = breakdown(viewed.filter(city__in=cities), "city")

    funnels = {}
    if staff.has_perm("core.view_stay"):
        parking = parking_journey(current, start, now)
        if parking:
            funnels["parking"] = parking

    timestamp = now.isoformat().replace("+00:00", "Z")
    return {
        "version": 1,
        "timezone": "UTC",
        "coverage_from": coverage.isoformat() if coverage else None,
        "as_of": timestamp,
        "through": timestamp,
        "dates": [d.isoformat() for d in dates],
        "provisional_from": (now.date() - timedelta(days=7)).isoformat(),
        "totals": totals,
        "daily": daily,
        "series": series,
        "breakdowns": breakdowns,
        "funnels": funnels,
    }
