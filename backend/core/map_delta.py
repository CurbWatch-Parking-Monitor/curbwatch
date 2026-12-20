"""Incremental hourly publications under the same city lock as the municipal merge."""

from collections import Counter
from datetime import date
from hashlib import sha256
from itertools import chain

from django.db.models import Q
from django.utils import timezone

from . import atlas
from .models import ActivitySlice, Block, MapChange, PublicViolation
from .providers import baltimore_archive, buffalo, new_york_city, syracuse, washington_dc
from .providers.rollups import Activity

EMPTY = ({}, {}, 0, 0)
COUNTERS = ("methods", "total", "mapped", "days")


def journal(cursor, city, where, args, moved):
    # Only persist changed sides within the *old* period. The final batch
    # separately adds new coverage and expires dates using the updated archive.
    if "baseline" not in city.atlas:
        return
    bounds = [city.coverage_start, city.coverage_end]
    if moved:
        where = f"({where} OR (i.number IS NOT NULL AND saved.issued_on = ANY(%s)))"
        args = [*args, [d for d in moved if d]]
    cursor.execute(
        f"""
        INSERT INTO core_mapchange(city_id,added,feature)
        SELECT %s,false,saved.feature FROM core_publicviolation saved
        LEFT JOIN incoming i ON i.number=saved.ticket_number
        WHERE saved.city_id=%s AND saved.in_feed AND ({where})
          AND saved.issued_on BETWEEN %s AND %s
          AND saved.feature IS DISTINCT FROM i.feature
        UNION ALL
        SELECT %s,true,i.feature FROM incoming i
        LEFT JOIN core_violationkey k ON k.city_id=%s AND k.ticket_number=i.number
        LEFT JOIN core_publicviolation saved ON saved.id=k.id AND saved.city_id=%s
          AND saved.issued_on BETWEEN %s AND %s AND saved.in_feed
        WHERE i.issued_on BETWEEN %s AND %s AND saved.feature IS DISTINCT FROM i.feature
        """,
        [city.pk, city.pk, *args, *bounds, city.pk, city.pk, city.pk, *bounds, *bounds],
    )


def baseline(totals, network):
    return dict(
        network=network,
        rows=totals.rows,
        **{k: dict(getattr(totals, k)) for k in COUNTERS},
        **({"addresses": totals.addresses} if hasattr(totals, "addresses") else {}),
    )


def shift_counts(dest, removed, added):
    dest.subtract(removed)
    dest.update(added)
    if any(n < 0 for n in dest.values()):
        raise ValueError("Inconsistent municipal change set")
    return +dest


def masks(hours, end):
    slots = {}
    for stamp in hours:
        ordinal, hour = divmod(int(stamp), 24)
        slot = str(date.fromordinal(ordinal).weekday() * 24 + hour)
        slots[slot] = slots.get(slot, 0) | 1 << ((end.toordinal() - ordinal) // 7)
    return slots


def validate(city, provider, batch, stats, start, end):
    # Apply the same coverage checks as a clean import using just the
    # small aggregate counters. Do not iterate the network to make a report.
    if provider is baltimore_archive:
        baltimore_archive.validate(stats)
    elif provider is washington_dc:
        if stats.mapped.total() < stats.rows * 0.7 or len(stats.mapped) != 4:
            raise ValueError("DC placement coverage below publication threshold")
    elif provider is new_york_city:
        report = provider.placement(stats, start)
        provider.validate_release(report)
        report.update(blocks=city.summary["blocks"], coverage_end=str(end))
        if "counts" in batch.state:
            report["rows"] = sum(
                n
                for days in batch.state["counts"].values()
                for day, n in days.items()
                if str(start) <= day <= str(end)
            )
            report["methods"]["excluded_code"] = report["rows"] - report["eligible"]
        city.summary["placement"] = report
    elif provider is buffalo:
        report = provider.placement(
            stats, start, end, batch.state["versions"], city.summary["blocks"]
        )
        report.pop("daily")
        city.summary["placement"] = report


def update(city, provider, batch, counts, start, end):
    initial = city.atlas["baseline"]
    network = batch.streets
    if provider is syracuse:
        stats_index = initial.get("addresses")
        if not stats_index:
            stats_index = syracuse.placement_index(syracuse.index(batch.streets)[0])
        network = syracuse.from_placement_index(stats_index)
    changes = MapChange.objects.filter(city=city)
    archive = PublicViolation.objects.filter(city=city, in_feed=True)
    old = Q(issued_on__range=(city.coverage_start, city.coverage_end))
    new = Q(issued_on__range=(start, end))

    def side(added):
        rows = changes.filter(added=added).values_list("feature", flat=True).iterator()
        if start != city.coverage_start or end != city.coverage_end:
            boundary = (new & ~old) if added else (old & ~new)
            rows = chain(
                rows, archive.filter(boundary).values_list("feature", flat=True).iterator()
            )
        first = next(rows, None)
        if first is None:
            return Activity(end)
        # The journal references the old period and may include expiring dates.
        return provider.summarize(
            network, chain([first], rows), min(start, city.coverage_start), end
        )

    minus, plus = side(False), side(True)
    stats = Activity(end)
    if provider is syracuse:
        stats.addresses = stats_index
    stats.rows = initial["rows"] + plus.rows - minus.rows
    for k in COUNTERS:
        setattr(stats, k, shift_counts(Counter(initial[k]), getattr(minus, k), getattr(plus, k)))
    validate(city, provider, batch, stats, start, end)
    sources = set(minus.blocks) | set(plus.blocks)
    # The first date of a new period can lose an overnight window whose
    # start day just expired. Re-evaluate only blocks with evidence on that edge.
    if start != city.coverage_start:
        edge = archive.filter(issued_on=start).values_list("feature", flat=True)
        sources.update(provider.summarize(network, edge, start, end).blocks)
    names = list(syracuse.CATEGORY_NAMES if provider is syracuse else provider.CATEGORIES)
    city.coverage_start = start
    changed = []
    recalculated = False
    groups = set()
    before_end = city.coverage_end
    city.coverage_end = end
    affected = Block.objects.filter(city=city, source_key__in=sources)
    for block in affected.iterator(chunk_size=250):
        key = block.source_key
        a, b = minus.blocks.get(key, EMPTY), plus.blocks.get(key, EMPTY)
        ev = block.evidence
        hours = shift_counts(
            Counter({int(k): v for k, v in ev["hours"].items()}),
            minus.hits.get(key, {}),
            plus.hits.get(key, {}),
        )
        amounts = [ev["amount"] + b[2] - a[2], ev["n"] + b[3] - a[3]]
        cats = shift_counts(
            Counter({names.index(label): n for label, n in block.map_details["categories"]}),
            a[1],
            b[1],
        )
        previous = dict(block.map_details["categories"])
        slots = masks(hours, end)
        evidence = dict(
            hours={str(k): v for k, v in hours.items()}, amount=amounts[0], n=amounts[1]
        )
        if (
            evidence == ev
            and before_end == end
            and previous == {names[i]: n for i, n in cats.items()}
        ):
            continue
        if sum(hours.values()) != cats.total() or amounts[1] < 0:
            raise ValueError("Inconsistent block totals")
        city.summary["tickets"] += cats.total() - block.tickets
        for label, n in previous.items():
            city.summary["categories"][label] -= n
        for i, n in cats.items():
            city.summary["categories"][names[i]] += n
        old_masks = block.slots
        block.evidence = evidence
        block.slots = slots
        block.tickets = cats.total()
        block.map_details.update(
            categories=[
                [names[i], n] for i, n in sorted(cats.items(), key=lambda pair: (-pair[1], pair[0]))
            ],
            fine=round(amounts[0] / amounts[1]) if amounts[1] else None,
        )
        if slots != old_masks or before_end != end:
            atlas.calculate(block, city)
            recalculated = True
        changed.append(block)
        groups.add(block.group)
    if len(sources) != affected.count():
        raise ValueError("Street identity changed during incremental import")
    if city.summary["tickets"] <= 0:
        raise ValueError("No ticket locations matched the street network")
    city.summary["history"] = counts | dict(
        window_total=stats.rows, window_unmapped=stats.rows - city.summary["tickets"]
    )
    city.atlas["baseline"] = baseline(stats, batch.state.get("network"))
    if changed or before_end != end:
        Block.objects.bulk_update(
            changed, ["evidence", "slots", "tickets", "map_details", "windows"], batch_size=100
        )
        city.generated_at = timezone.now()
        atlas.publish_files(
            city,
            Block.objects.filter(city=city, group__in=groups),
            partial=True,
            recalculated=recalculated,
            streets_changed={b.street for b in changed},
        )
        city.revision = sha256(
            atlas.wire(
                [atlas.MODEL, str(end), [f["hash"] for k, f in sorted(city.atlas["files"].items())]]
            )
        ).hexdigest()
        # Legacy JSON is materialized only on explicit requests.
        city.snapshot = b""
        city.save(
            update_fields=["snapshot", "revision", "coverage_start", "coverage_end", "generated_at"]
        )
        ActivitySlice.objects.filter(city=city).delete()
    city.save(update_fields=["summary", "atlas"])
    changes.delete()
    return city.summary
