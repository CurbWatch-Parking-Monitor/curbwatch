from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

from django.contrib.gis.db.models.functions import Distance
from django.contrib.gis.geos import Point
from django.contrib.gis.measure import D
from django.db.models import Q, Subquery
from django.db.models.fields.json import KT
from django.db.models.functions import Coalesce
from django.utils import timezone

from core.activity import activity
from core.models import Block, City, Ticket
from core.plate_checks import SYRACUSE
from core.providers import buffalo, montgomery, washington_dc
from core.providers.syracuse_portal import PENDING_STATUS_ID
from core.providers.ticket_agencies import TICKET_ONLY

from .access import missing
from .checks import accepting

PAGE = 50
PAID = Q(details__status_id=19) | Q(details__status__iexact="Paid in full")
OUTSTANDING = (
    Q(details__balance_cents__gt=0)
    & ~Q(details__balance_cents=None)
    & ~Q(vehicle__city_id=SYRACUSE, details__contains={"status_id": PENDING_STATUS_ID})
)


def coverage(city):
    return dict(
        city=city.pk,
        timezone=city.timezone,
        coverage_start=city.coverage_start,
        coverage_end=city.coverage_end,
        attribution=city.summary.get("attribution", ""),
        revision=city.revision,
    )


def cities(*_):
    return {
        "results": [
            dict(**coverage(c), name=c.name, state=c.state, ticket_checks=accepting(c.pk))
            for c in City.objects.filter(coverage_end__isnull=False)
            .defer("snapshot", "archive_state", "atlas")
            .order_by("code")
        ]
    }


def status(*_):
    from .checks import provider_status

    return {
        "status": "ok",
        "cities": [
            dict(
                city=c.pk, map_updated_at=c.last_success or c.generated_at, **provider_status(c.pk)
            )
            for c in City.objects.filter(coverage_end__isnull=False)
            .defer("snapshot", "archive_state", "atlas")
            .order_by("code")
        ],
    }


def estimates(args, compare=False):
    point = Point(args.longitude, args.latitude, srid=4326)
    candidates = (
        Block.objects.filter(geometry__dwithin=(point, D(m=500 if compare else 150)))
        .annotate(distance=Distance("geometry", point))
        .order_by("distance", "key")
    )
    if compare:
        candidates = candidates.filter(city_id=Subquery(candidates.values("city_id")[:1]))
    results = []
    for block in candidates.select_related("city").defer(
        "city__snapshot", "city__atlas", "city__archive_state"
    )[: 5 if compare else 1]:
        results.append(
            dict(
                **coverage(block.city),
                key=block.key,
                street=block.street,
                number=block.number,
                meters=round(block.distance.m, 1),
                **{
                    k: v
                    for k, v in activity(block, args.start, args.hours).items()
                    if k != "revision"
                },
            )
        )
    if not results:
        raise missing()
    return sorted(results, key=lambda b: (b["chance"] is None, b["chance"] or 0, b["meters"]))


def freshness(vehicle):
    # Publication-based monitoring can have no new release for a week.
    age = timedelta(days=8) if vehicle.source_updated_at else timedelta(hours=2)
    return dict(
        id=vehicle.pk,
        city=vehicle.city_id,
        last_success=vehicle.last_success,
        source_updated_at=vehicle.source_updated_at,
        stale=bool(
            vehicle.failures
            or not vehicle.last_success
            or vehicle.last_success < timezone.now() - age
        ),
    )


def page(qs, n, encode):
    start = (n - 1) * PAGE
    items = list(qs[start : start + PAGE + 1])
    return {
        "results": [encode(x) for x in items[:PAGE]],
        "next_page": n + 1 if len(items) > PAGE else None,
    }


def vehicles(access, args, *_):
    return page(
        access.vehicles(),
        args.page,
        lambda v: dict(
            **freshness(v),
            state=v.state,
            masked_plate="••••" + (v.plate[-2:] if len(v.plate) > 2 else ""),
        ),
    )


def summary(access, args, *_):
    vehicle = access.vehicle(args.id)
    totals = dict(outstanding=0, paid=0, known_balance_cents=0, tickets=0)
    details = freshness(vehicle)
    # A zero balance at eTIMS or PayIt cannot establish a complete payment history.
    complete = not details["stale"] and vehicle.city_id not in (
        washington_dc.CODE,
        montgomery.CODE,
        buffalo.CODE,
        *TICKET_ONLY,
    )
    for record in (
        Ticket.objects.filter(vehicle=vehicle).values_list("details", flat=True).iterator()
    ):
        totals["tickets"] += 1
        balance = record.get("balance_cents")
        if balance is None:
            complete = False
        elif balance > 0:
            totals["known_balance_cents"] += balance
            if vehicle.city_id != SYRACUSE or record.get("status_id") != PENDING_STATUS_ID:
                totals["outstanding"] += 1
        if record.get("status_id") == 19 or str(record.get("status", "")).lower() == "paid in full":
            totals["paid"] += 1
    return dict(**details, **totals, complete=complete)


def ticket_data(t):
    data = t.details
    day = data.get("issue_day") or data.get("issued_on")
    if not day and data.get("issued_at"):
        day = (
            datetime.fromisoformat(data["issued_at"])
            .astimezone(ZoneInfo("America/New_York"))
            .date()
        )
    return dict(
        id=t.public_id,
        vehicle=t.vehicle_id,
        number=t.number,
        issued_on=day,
        issued_at=data.get("issued_at"),
        description=data.get("description") or "",
        status=data.get("status") or "Unknown",
        balance_cents=data.get("balance_cents"),
        fine_cents=data.get("fine_cents"),
        updated_at=t.updated_at,
    )


def ticket(access, args, *_):
    t = Ticket.objects.filter(vehicle__in=access.vehicles(), public_id=args.id).first()
    if t is None:
        raise missing()
    return ticket_data(t)


def tickets(access, args, *_):
    from .contracts import Search

    cars = access.vehicles()
    if not isinstance(args, Search):
        args = Search(page=args.page, vehicle=args.id)
    if args.vehicle:
        cars = cars.filter(pk=access.vehicle(args.vehicle).pk)
    if args.city:
        cars = cars.filter(city_id=args.city)
    qs = Ticket.objects.filter(vehicle__in=cars)
    if args.status:
        choices = {"paid": PAID, "outstanding": OUTSTANDING}
        qs = qs.filter(choices.get(args.status.lower(), Q(details__status__iexact=args.status)))
    if args.updated_since:
        qs = qs.filter(updated_at__gte=args.updated_since)
    if args.issued_from or args.issued_to:
        from django.db.models import DateTimeField, TextField
        from django.db.models.functions import Cast, TruncDate

        qs = qs.annotate(
            issued=Coalesce(
                KT("details__issue_day"),
                KT("details__issued_on"),
                Cast(
                    TruncDate(
                        Cast(KT("details__issued_at"), DateTimeField()),
                        tzinfo=ZoneInfo("America/New_York"),
                    ),
                    TextField(),
                ),
            )
        )
        if args.issued_from:
            qs = qs.filter(issued__gte=args.issued_from.isoformat())
        if args.issued_to:
            qs = qs.filter(issued__lte=args.issued_to.isoformat())
    result = page(qs.order_by("-updated_at", "-id"), args.page, ticket_data)
    result["coverage"] = [freshness(v) for v in cars]
    return result
