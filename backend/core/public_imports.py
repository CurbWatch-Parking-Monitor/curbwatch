"""Plan authoritative, bounded downloads before taking the city write lock."""

import hashlib
import json
from collections.abc import Iterable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from datetime import date, datetime, timedelta

from .models import PublicViolation
from .providers import (
    dc_source,
    montgomery,
    montgomery_source,
    new_york_city,
    nyc_source,
    syracuse,
    washington_dc,
)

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
    # Syracuse publishes a separate, static 2007–2022 layer. Keep its
    # coverage independent so the modern feed can never retire those rows.
    years = state.get("historical_years", {}).copy()
    if full and not state.get("pending"):
        years.clear()
    if syracuse.HISTORICAL_YEARS:
        historical_version = syracuse.revision(syracuse.HISTORICAL)
        for year in syracuse.HISTORICAL_YEARS:
            if years.get(str(year)) == historical_version:
                continue
            years[str(year)] = historical_version
            return Download(
                syracuse.fetch_year(year, historical_version),
                None,
                state | {"historical_years": years, "pending": True},
                [(date(year, 1, 1), date(year, 12, 31))],
                pending=True,
            )
    version = syracuse.revision()
    if state.get("version", 0) > version:
        raise ValueError("Stale Syracuse release")
    if not full and state.get("version") == version:
        if state.get("pending"):
            return Download((), None, state | {"pending": False}, [])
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
            if k != "undated" and str(syracuse.CURRENT_START) <= k < str(since.replace(day=1))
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
        {"version": version, "network": fingerprint(streets), "historical_years": years},
        [(since or syracuse.CURRENT_START, date.max), *corrections] if since or years else None,
        undated=True,
    )


def dc_download(city, full, since):
    state = city.archive_state if city else {}
    old = state.get("months", {})
    today = datetime.now(dc_source.ZONE).date()
    # Keep the pending list with the committed rows. Refresh the catalogue
    # after a failed request or a new month, retaining completed checkpoints.
    if (
        state.get("remaining")
        and not city.failures
        and state["listed"] == str(today.replace(day=1))
    ):
        changed = {date.fromisoformat(k): tuple(v) for k, v in state["remaining"].items()}
        end = date.fromisoformat(state["target_end"])
    else:
        origin = dc_source.FIRST_MONTH
        floor = origin
        if old and not full and state.get("history_origin") == str(origin):
            # Always cover gaps since the last release, even after a long outage.
            floor = date.fromisoformat(max(old))
            if since:
                floor = max(origin, min(floor, since))
        layers = dc_source.months(today, floor, defer_history=not since or full)
        end = dc_source.month_end(max(layers))
        if city and end < city.coverage_end:
            raise ValueError("Refusing older coverage")
        first = str(min(layers))
        if any(k >= first and date.fromisoformat(k) not in layers for k in old):
            raise ValueError("DC archive is missing a previously published month")
        changed = {}
        for day, (url, count) in layers.items():
            saved = old.get(str(day))
            if full or not saved or saved[0] != url or (count is not None and saved[1] != count):
                changed[day] = url, count
    if not changed:
        return None
    months = old.copy()
    # Download one older month at a time. Limit the final batch too, since
    # each DC file is read twice for verification within a single worker lease.
    pending = len(changed) > 3
    for day in [min(changed)] if pending else changed:
        url, count = changed[day]
        if count is None:
            count = dc_source.layer_count(url)
            if count <= 1:
                raise ValueError(f"Incomplete DC archive month {day:%Y-%m}")
            changed[day] = (url, count)
    if pending:
        month = min(changed)
        layer = changed.pop(month)
        months[str(month)] = list(layer)
        return Download(
            washington_dc.fetch_tickets({month: layer}, fresh=True),
            None,
            state
            | {
                "months": months,
                "listed": str(today.replace(day=1)),
                "target_end": str(end),
                "pending": True,
                "remaining": {str(k): list(v) for k, v in changed.items()},
            },
            [(month, dc_source.month_end(month))],
            end,
            pending=True,
        )
    months.update({str(k): list(v) for k, v in changed.items()})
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
        {"months": months, "network": network, "history_origin": str(dc_source.FIRST_MONTH)},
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
    fiscal = today.year + int(today.month >= 7)
    floor = source.FIRST_MONTH
    previous = state.get("versions", {})
    # Older builds only monitored the map's fiscal years. Do not accept an
    # unchanged release as evidence that the entire collection was loaded.
    history = state.get("history_origin") == str(floor)
    resume = False
    if history and previous and (state.get("pending") or not (full or since)):
        if source.fiscal_file(fiscal) in previous and source.versions(list(previous)) == previous:
            if not state.get("pending"):
                return None
            resume = True
    if resume:
        versions = previous
        end = date.fromisoformat(state["target_end"])
        start = end - 363 * DAY
        through = date.fromisoformat(state["through"])
    else:
        start, end, versions = source.release(today)
        through = today
        datasets = {source.fiscal_file(y) for y in range(min(source.FISCAL), fiscal + 1)}
        missing = sorted(datasets - versions.keys())
        if missing:
            versions.update(source.versions(missing))
    if end < city.coverage_end:
        raise ValueError("Refusing older coverage")
    if previous.keys() - versions.keys():
        raise ValueError("NYC fiscal file missing from release")
    if any(versions[k] < v for k, v in previous.items()):
        raise ValueError("Stale NYC fiscal release")

    old = state.get("counts", {})
    if resume:
        target = state["target_counts"]
        changed = set(state["remaining_dates"])
    else:
        # Same-count files still participate when a date changes in a different
        # fiscal file. Count across the collection before selecting any exports.
        def inventory(dataset):
            if (
                history
                and not (full or since)
                and previous.get(dataset) == versions[dataset]
                and dataset in old
                and not state.get("pending")
            ):
                prior_end = date.fromisoformat(state["through"])
                if prior_end >= through:
                    return old[dataset]
                return old[dataset] | source.inventory(dataset, prior_end + DAY, through)
            return source.inventory(dataset, floor, through)

        datasets = sorted(versions.keys() - {source.STREETS})
        with ThreadPoolExecutor(max_workers=3) as pool:
            target = dict(zip(datasets, pool.map(inventory, datasets), strict=True))
        changed = set()
        for dataset, current in target.items():
            prior = old.get(dataset, {})
            for key in current.keys() | prior.keys():
                if full or current.get(key) != prior.get(key):
                    changed.add(key)
        if any(
            sum(c.get(str(start + i * DAY), 0) for c in target.values()) < 5000 for i in range(364)
        ):
            raise ValueError("Incomplete NYC issue day")

    # Bound work per transaction, including a full repair or an upgrade from
    # the shorter import. Keep the seed live until the final batch validates.
    counts = {dataset: old.get(dataset, {}).copy() for dataset in target}
    early = bool(changed and min(changed) < str(floor))
    if early:
        selected = {day for day in changed if day < str(floor)}
        ranges = [(date.min, floor - DAY)]
    elif changed:
        month = min(changed)[:7]
        selected = {day for day in changed if day.startswith(month)}
        ranges = contiguous(date.fromisoformat(day) for day in selected)
    else:
        selected, ranges = set(), []
    for dataset, days in target.items():
        for key in selected:
            if key in days:
                counts[dataset][key] = days[key]
            else:
                counts[dataset].pop(key, None)
    remaining = changed - selected
    pending = bool(remaining)
    network = versions[source.STREETS]
    result = dict(
        versions=versions,
        counts=counts,
        history_origin=str(floor),
        network=network,
        through=str(through),
        pending=pending,
    )
    if pending:
        result.update(target_counts=target, target_end=str(end), remaining_dates=sorted(remaining))

    # No centerlines or placement work for historical archive-only months.
    streets = None
    if not pending or any(a <= end and b >= start for a, b in ranges):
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
        streets = new_york_city.StreetIndex(
            source.verified_rows(path, source.count(source.STREETS))
        )

    def rows():
        for first, last in ranges:
            for dataset, daily in counts.items():
                for row in source.read_issues(dataset, versions[dataset], first, last, daily):
                    if row[2] in new_york_city.BY_CODE:
                        yield row
        if source.versions(list(versions)) != versions:
            raise ValueError("NYC data changed during download")

    return Download(rows(), streets, result, ranges, end, undated=early, pending=pending)


def montgomery_download(city=None, full=False):
    """Reconcile only the published fiscal year, preserving earlier county releases."""
    source = montgomery_source
    versions = source.revisions()
    previous = city.archive_state.get("versions", {}) if city else {}
    if any(versions[key] < v for key, v in previous.items()):
        raise ValueError("Stale Montgomery County release")
    if not full and previous == versions:
        return None
    days = source.inventory()
    start, end = source.coverage(days)
    if city and end < city.coverage_end:
        raise ValueError("Refusing older Montgomery County coverage")
    streets = montgomery.StreetIndex(*source.roads())
    if city and len(streets.lines) < 0.9 * city.summary["blocks"]:
        raise ValueError("Bethesda street inventory shrank unexpectedly")
    return Download(
        streets.features(source.tickets(days, versions)),
        streets,
        dict(
            versions=versions,
            map_start=str(start),
            through=str(end),
            expected_rows=sum(days.values()),
        ),
        [(start, end)],
        end,
    )
