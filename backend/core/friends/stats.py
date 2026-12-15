"""Private monitored-ticket aggregates shared by profiles, boards, and receipts.

Only Snapshot.data contains public-safe fields, and callers must filter it by
the viewer's current grants. Citation keys stay inside the calculation.
"""

from bisect import bisect_left, bisect_right
from collections import Counter
from dataclasses import dataclass
from datetime import date, datetime
from functools import lru_cache
from zoneinfo import ZoneInfo

from ..models import Ticket
from ..providers import new_york_city
from .coverage import DAY, observations
from .coverage import record_check as record_check
from .models import FriendSelection

SYRACUSE = "us-ny-syracuse"
NYC = new_york_city.CODE


@dataclass(frozen=True)
class Citation:
    day: date
    fine: int | None
    paid: int | None
    category: str
    charges: int | None


@dataclass(frozen=True)
class Snapshot:
    start: date | None
    end: date
    complete: bool
    delayed: bool
    unknown_dates: int | None
    citations: dict[tuple[str, str], Citation]
    data: dict


def day_of(ticket):
    """Use each issuer's local date, including portals with no time of day."""
    details = ticket.details
    day = details.get("issue_day") or details.get("issued_on")
    try:
        if day:
            return date.fromisoformat(day)
        if details.get("issued_at"):
            stamp = datetime.fromisoformat(details["issued_at"])
            zone = ZoneInfo(ticket.vehicle.city.timezone)
            return stamp.astimezone(zone).date() if stamp.tzinfo else stamp.date()
    except (TypeError, ValueError, OverflowError):
        pass
    return None


CATEGORIES = {
    "meter": ("METER", "OTIME", "OVERTIME", "TIME LIMIT", "MUNI MTR"),
    "hydrant": ("HYDRANT",),
    "accessibility": ("HANDICAP", "ACCESSIBLE", "DISABLED"),
    "permit": ("PERMIT", "LIMITED PARKING"),
    "registration": ("REGIST", "INSPECTION", "REG STICKER", "INSP STICKER", "PLATE"),
    "street_cleaning": ("STREET CLEAN", "SWEEP", "ALT SIDE", "ODD/EVEN", "ALTERNATE PARKING"),
    "loading": ("LOADING", "BUS ZONE", "BUS STOP"),
    "obstruction": ("BLOCKING", "DOUBLE PARK", "OBSTRUCT", "DRIVEWAY", "SIDEWALK", "CROSSWALK"),
    "restricted_zone": ("NO STANDING", "NO STOPPING", "NO PARKING", "NO STPNG"),
}


def _category(description):
    text = str(description or "").upper()
    for category, markers in CATEGORIES.items():
        if any(marker in text for marker in markers):
            return category
    return "other"


def _cents(value):
    return value if type(value) is int and value >= 0 else None


def _citation(ticket, day):
    city = ticket.vehicle.city_id
    details = ticket.details
    fine = _cents(details.get("fine_cents"))
    paid = _cents(details.get("paid_cents")) if city == NYC else None
    charges = None
    if city == SYRACUSE:
        # The portal normalizes absent violation amounts to zero. Don't turn
        # that into a known fine or infer payments from status or balance.
        fine = fine or None
        if details.get("status_id") == 19 or details.get("status") == "Paid in full":
            surcharge = _cents(details.get("surcharge_cents"))
            fees = _cents(details.get("additional_fees_cents"))
            if fine is not None and surcharge is not None and fees is not None:
                charges = fine + surcharge + fees
    return Citation(day, fine, paid, _category(details.get("description")), charges)


@dataclass(frozen=True)
class _History:
    citations: dict[tuple[str, str], Citation]
    unknown: int
    spans: list[tuple[date, date]]
    baseline: date | None
    release: date | None


def _history(owner_id):
    selection = FriendSelection.objects.filter(user_id=owner_id).only("pk").first()
    if not selection:
        return _History({}, 0, [], None, None)
    vehicles = {
        v.pk: v
        for v in selection.vehicles.filter(user_id=owner_id)
        .select_related("city")
        .only("city__timezone", "source_updated_at", "failures")
        .order_by()
    }
    # Excluding one copy suppresses all copies on this owner's registrations.
    seen = {
        (city, number.strip().upper())
        for city, number in selection.excluded.filter(vehicle__user_id=owner_id)
        .order_by()
        .values_list("vehicle__city_id", "number")
    }
    citations = {}
    unknown = 0
    # Process the latest correction first. Retain no plates, descriptions or raw details.
    for ticket in (
        Ticket.objects.filter(vehicle_id__in=vehicles)
        .only("vehicle_id", "number", "details")
        .order_by("-updated_at", "-pk")
        .iterator()
    ):
        ticket.vehicle = vehicles[ticket.vehicle_id]
        key = (ticket.vehicle.city_id, ticket.number.strip().upper())
        if key in seen:
            continue
        seen.add(key)
        day = day_of(ticket)
        if day is None:
            unknown += 1
        else:
            citations[key] = _citation(ticket, day)
    return _History(citations, unknown, *observations(vehicles.values()))


def _streaks(spans, days, start, end):
    """Count observed calendar days between issuance days. Never cross a gap."""
    longest = current = None
    ordered = sorted(set(days))
    for first, last in spans:
        first, last = max(first, start), min(last, end)
        if first > last:
            continue
        cursor = first
        for issued in ordered[bisect_left(ordered, first) : bisect_right(ordered, last)]:
            longest = max(longest or 0, (issued - cursor).days)
            cursor = issued + DAY
        tail = (last - cursor).days + 1
        longest = max(longest or 0, tail)
        if last == end:
            current = tail
    return current, longest


def comparable_start(owner_id, end):
    """Only the uninterrupted observed interval ending today can support an all-time race."""
    return next((first for first, last in _history(owner_id).spans if first <= end <= last), None)


def snapshot(owner_id, start, end):
    """Recompute from current selection and corrected rows, using inclusive dates."""
    return _snapshot(_history(owner_id), start, end)


def calculator():
    """Cache only for the lifetime of one read, e.g. a twelve-month award calculation."""
    history = lru_cache(maxsize=256)(_history)

    @lru_cache(maxsize=256)
    def calculate(owner_id, start, end):
        return _snapshot(history(owner_id), start, end)

    return calculate


def _snapshot(history, start, end):
    spans = history.spans
    baseline = history.baseline
    delayed = history.release is not None and history.release < end
    unrestricted = start is None
    unknown = history.unknown
    citations = {
        key: row
        for key, row in history.citations.items()
        if row.day <= end and (start is None or row.day >= start)
    }
    rows = citations.values()
    days = [row.day for row in rows]
    if unrestricted:
        start = min(days + ([baseline] if baseline and baseline <= end else []), default=None)
    complete = (
        start is not None
        and start <= end
        and not unknown
        and any(first <= start and last >= end for first, last in spans)
    )
    current = longest = None
    if start and not unknown:
        current, longest = _streaks(spans, days, start, end)

    fines = [row.fine for row in rows if row.fine is not None]
    payments = [row.paid for row in rows if row.paid is not None]
    charges = [row.charges for row in rows if row.charges is not None]
    categories = Counter(row.category for row in rows)
    top = min(categories, key=lambda key: (-categories[key], key), default=None)
    data = {
        "counts": {
            "total": len(rows),
            # Undated history may precede a grant. Do not reveal its size
            # outside an unrestricted historical query.
            "unknown_dates": unknown if unrestricted else None,
            "complete": complete,
        },
        "fines": {
            "total_cents": sum(fines) if fines or (complete and not rows) else None,
            "highest_cents": max(fines, default=None),
            "complete": complete and len(fines) == len(rows),
        },
        "payments": {
            "total_cents": sum(payments) if payments or (complete and not rows) else None,
            "paid_in_full_charges_cents": sum(charges) if charges else None,
            "complete": complete and len(payments) == len(rows),
        },
        "streaks": {"current_days": current, "longest_days": longest, "complete": complete},
        "categories": {"top": top, "repeat": categories[top], "complete": complete},
    }
    return Snapshot(start, end, complete, delayed, data["counts"]["unknown_dates"], citations, data)
