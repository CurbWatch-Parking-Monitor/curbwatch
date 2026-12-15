"""Plan authoritative, bounded downloads before taking the city write lock."""

import hashlib
import json
from collections.abc import Iterable
from dataclasses import dataclass
from datetime import date, datetime, timedelta

from django.db.models import Min

from .models import PublicViolation
from .providers import dc_source, new_york_city, nyc_source, syracuse, washington_dc

DAY = timedelta(days=1)


@dataclass
class Download:
    rows: Iterable
    streets: object
    state: dict
    # None means an authoritative whole-city download. Empty means no ticket writes.
    ranges: list[tuple[date, date]] | None
    end: date | None = None
    undated: bool = False
    pending: bool = False


def fingerprint(rows):
    digest = hashlib.sha256()
    for row in rows:
        digest.update(json.dumps(row, sort_keys=True, separators=(",", ":")).encode())
        digest.update(b"\n")
    return digest.hexdigest()


def syracuse_download(city, full):
    state = city.archive_state
    version = syracuse.revision()
    if state.get("version", 0) > version:
        raise ValueError("Stale Syracuse release")
    if not full and state.get("version") == version:
        return None
    # The newest issue day is partial. Include a week for late postings and
    # corrections, plus all undated records. Full reconciliation is explicit.
    since = None
    corrections = []
    if not full and state.get("through"):
        since = date.fromisoformat(state["through"]) - timedelta(days=6)
        archived = {
            date.fromisoformat(k): v[1]
            for k, v in state["stats"].items()
            if k != "undated" and k < str(since.replace(day=1))
        }
        if since.day != 1:
            archived[since.replace(day=1)] = PublicViolation.objects.filter(
                city=city, in_feed=True, issued_on__gte=since.replace(day=1), issued_on__lt=since
            ).count()
        published = syracuse.older_counts(since)
        for month in sorted(archived.keys() | published.keys()):
            if published.get(month, 0) != archived.get(month, 0):
                corrections.append((month, min(dc_source.month_end(month), since - DAY)))
    streets = syracuse.fetch_streets()
    return Download(
        syracuse.fetch_tickets(since, version, corrections=corrections),
        streets,
        {"version": version, "network": fingerprint(streets)},
        [(since, date.max), *corrections] if since else None,
        undated=True,
    )


def dc_download(city, full, since):
    state = city.archive_state if city else {}
    old = state.get("months", {})
    floor = min([date.fromisoformat(k) for k in old] + ([since] if since else []), default=None)
    if city and not old:
        # Upgrades can have many archived months but no incremental checkpoint yet.
        earliest = PublicViolation.objects.filter(city=city).aggregate(first=Min("issued_on"))[
            "first"
        ]
        if earliest and (not floor or earliest < floor):
            floor = earliest.replace(day=1)
    layers = dc_source.months(datetime.now(dc_source.ZONE).date(), floor)
    end = dc_source.month_end(max(layers))
    if city and end < city.coverage_end:
        raise ValueError("Refusing older coverage")
    months = {day.isoformat(): list(layer) for day, layer in layers.items()}
    if old.keys() - months.keys():
        raise ValueError("DC archive is missing a previously published month")
    changed = {
        day: layer
        for day, layer in layers.items()
        if full or old.get(day.isoformat()) != list(layer)
    }
    if not changed:
        return None
    streets = washington_dc.fetch_streets()
    network = fingerprint(
        (
            sorted(streets.blocks.items()),
            sorted(streets.links.items()),
            sorted(streets.limits.items()),
            sorted(streets.ranges.items()),
        )
    )
    return Download(
        washington_dc.fetch_tickets(changed, fresh=True),
        streets,
        {"months": months, "network": network},
        [(day, dc_source.month_end(day)) for day in changed],
        end,
    )


def contiguous(days):
    ranges = []
    for day in sorted(days):
        if ranges and day.day != 1 and ranges[-1][1] + DAY == day:
            ranges[-1] = ranges[-1][0], day
        else:
            ranges.append((day, day))
    return ranges


def nyc_download(city, full, since):
    source = nyc_source
    state = city.archive_state
    today = datetime.now(new_york_city.ZONE).date()
    previous = state.get("versions", {})
    fiscal = today.year + int(today.month >= 7)
    resume = False
    if previous and not full and (not since or str(since) >= state["floor"]):
        if source.fiscal_file(fiscal) in previous and source.versions(list(previous)) == previous:
            if not state.get("pending"):
                return None
            resume = True
    if resume:
        versions = previous
        end = date.fromisoformat(state["target_end"])
        start = end - 363 * DAY
    else:
        start, end, versions = source.release(today)
    if end < city.coverage_end:
        raise ValueError("Refusing older coverage")
    floor = min(
        start.replace(day=1), since or start, date.fromisoformat(state.get("floor", str(start)))
    )
    for year in range(floor.year + int(floor.month >= 7), fiscal + 1):
        dataset = source.fiscal_file(year)
        if dataset not in versions:
            versions[dataset] = source.metadata(dataset)
    if previous.keys() - versions.keys():
        raise ValueError("NYC fiscal file missing from release")
    if any(versions[k] < v for k, v in previous.items()):
        raise ValueError("Stale NYC fiscal release")

    # Count all source rows, even camera records, before filtering. A new fiscal
    # file can post tickets for an older date. Re-read all files for that date.
    old = state.get("counts", {})
    counts = {}
    changed = set()
    for dataset in versions:
        if dataset == source.STREETS:
            continue
        if resume:
            current = state["target_counts"][dataset]
        else:
            current = source.inventory(dataset, floor, end)
        prior = old.get(dataset, {})
        counts[dataset] = current
        for day in current.keys() | prior.keys():
            if full or current.get(day) != prior.get(day):
                changed.add(date.fromisoformat(day))
    if any(sum(c.get(str(start + i * DAY), 0) for c in counts.values()) < 5000 for i in range(364)):
        raise ValueError("Incomplete NYC issue day")

    # Bound first-load WAL, temp files and Celery time. Completed months survive
    # a restart. The bundled map stays active until the entire window validates.
    pending = False
    target_counts = counts.copy()
    if (
        changed
        and not full
        and (not state.get("published") or since and str(since) < state["floor"])
    ):
        month = min(changed).replace(day=1)
        selected = {day for day in changed if day.replace(day=1) == month}
        pending = changed != selected
        if pending:
            for dataset, days in counts.items():
                saved = old.get(dataset, {}).copy()
                for day in selected:
                    if str(day) in days:
                        saved[str(day)] = days[str(day)]
                    else:
                        saved.pop(str(day), None)
                counts[dataset] = saved
            changed = selected

    ranges = contiguous(changed)
    network = versions[source.STREETS]
    result = dict(
        versions=versions, counts=counts, floor=str(floor), network=network, pending=pending
    )
    if pending:
        result.update(target_counts=target_counts, target_end=str(end))
    if (
        not ranges
        and state.get("network") == network
        and state.get("published")
        and end == city.coverage_end
    ):
        if source.versions(list(versions)) != versions:
            raise ValueError("NYC data changed during inventory")
        return Download((), None, result, [], end)
    source.prune_cache()
    path = source.extract(source.STREETS, source.ROAD_COLUMNS, None, network)
    streets = new_york_city.StreetIndex(source.verified_rows(path, source.count(source.STREETS)))

    def rows():
        for first, last in ranges:
            for dataset, daily in counts.items():
                for row in source.read_issues(dataset, versions[dataset], first, last, daily):
                    if row[2] in new_york_city.BY_CODE:
                        yield row
        if source.versions(list(versions)) != versions:
            raise ValueError("NYC data changed during download")

    return Download(rows(), streets, result, ranges, end, pending=pending)
