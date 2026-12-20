"""Plan authoritative, bounded downloads before taking the city write lock."""

import hashlib
import json
from collections.abc import Iterable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

from .import_errors import ImportValidationError
from .models import PublicViolation
from .providers import (
    baltimore_archive,
    baltimore_source,
    buffalo,
    buffalo_source,
    dc_source,
    montgomery,
    montgomery_source,
    new_york_city,
    nyc_source,
    syracuse,
    washington_dc,
)

DAY = timedelta(days=1)
# A complete date is the smallest safe unit for retiring missing records.
BATCH_ROWS = 20_000


def batch_end(first, last, counts, budget):
    total = 0
    for day in sorted(counts):
        if first <= day <= last:
            if total and total + counts[day] > budget:
                return day - DAY
            total += counts[day]
    return last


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
    label: str = ""
    # When a DC month spans multiple commits, verify the entire local month
    # before advancing the cursor to the next layer.
    completed_month: tuple[date, int] | None = None

    def describe(self):
        if self.label:
            return self.label
        if self.ranges:
            if self.undated and self.ranges[0][0] == date.min:
                last = self.ranges[-1][1]
                return (
                    f"undated and earlier issues through {last}" if last > date.min else "undated"
                )
            return f"{self.ranges[0][0]} to {self.ranges[-1][1]}"
        return "full feed" if self.ranges is None else "publication"


def fingerprint(rows):
    digest = hashlib.sha256()
    for row in rows:
        digest.update(json.dumps(row, sort_keys=True, separators=(",", ":")).encode())
        digest.update(b"\n")
    return digest.hexdigest()


def status_start(city):
    """Inclusive local issue date. The import cursor is independent of this window."""
    if city and (days := city.ticket_status_lookback_days):
        return datetime.now(ZoneInfo(city.timezone)).date() - (days - 1) * DAY
    return None


def older_ranges(city, origin, since, published):
    """Compare lightweight monthly totals, including the partial boundary month."""
    state = city.archive_state
    corrections = []
    archived = {
        date.fromisoformat(k): v[1]
        for k, v in state["stats"].items()
        if k != "undated" and str(origin.replace(day=1)) <= k < str(since.replace(day=1))
    }
    if since.day != 1:
        archived[since.replace(day=1)] = PublicViolation.objects.filter(
            city=city, in_feed=True, issued_on__gte=since.replace(day=1), issued_on__lt=since
        ).count()
    for month in sorted(archived.keys() | published.keys()):
        if published.get(month, 0) != archived.get(month, 0):
            corrections.append((month, min(dc_source.month_end(month), since - DAY)))
    return corrections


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
        raise ImportValidationError("Stale Syracuse release")
    cutoff = status_start(city)
    if (
        not full
        and state.get("version") == version
        and (not cutoff or state.get("status_days") == city.ticket_status_lookback_days)
    ):
        if state.get("pending"):
            return Download((), None, state | {"pending": False}, [])
        return None
    # Recheck the partial day even after a long outage. Monthly counts catch
    # older additions independently of the optional outcome refresh.
    since = None
    corrections = []
    if not full and state.get("through"):
        since = date.fromisoformat(state["through"])
        if cutoff:
            since = max(syracuse.CURRENT_START, min(since, cutoff))
        corrections = older_ranges(
            city, syracuse.CURRENT_START, since, syracuse.older_counts(since)
        )
    streets = syracuse.fetch_streets()
    return Download(
        syracuse.fetch_tickets(since, version, corrections=corrections),
        streets,
        {
            "version": version,
            "network": fingerprint(streets),
            "historical_years": years,
            "status_days": city.ticket_status_lookback_days,
        },
        [(since or syracuse.CURRENT_START, date.max), *corrections] if since or years else None,
        undated=True,
    )


def dc_download(city, full, since):
    state = city.archive_state if city else {}
    old = state.get("months", {})
    today = datetime.now(dc_source.ZONE).date()
    cutoff = status_start(city) if not full else None
    revisions = state.get("dc_revisions", {}).copy()
    starts = state.get("dc_starts", {}).copy()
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
        if (
            old
            and not full
            and not state.get("remaining")
            and state.get("history_origin") == str(origin)
        ):
            # Always cover gaps since the last release, even after a long outage.
            floor = date.fromisoformat(max(old))
            if cutoff:
                floor = max(origin, min(floor, cutoff))
            if since:
                floor = max(origin, min(floor, since))
        layers = dc_source.months(today, floor, defer_history=not since or full)
        end = dc_source.month_end(max(layers))
        if city and end < city.coverage_end:
            raise ImportValidationError("Refusing older coverage")
        first = str(min(layers))
        if any(k >= first and date.fromisoformat(k) not in layers for k in old):
            raise ImportValidationError("DC archive is missing a previously published month")
        changed = {}
        revisions, starts = {}, {}
        for day, (url, count) in layers.items():
            key = str(day)
            saved = old.get(key)
            # Dispositions change without changing the row count. Check the
            # municipal edit timestamp before downloading any unchanged month.
            refresh = False
            if cutoff and dc_source.month_end(day) >= cutoff:
                if count is None:
                    count = dc_source.layer_count(url)
                    if count <= 1:
                        raise ImportValidationError(f"Incomplete DC archive month {day:%Y-%m}")
                version = dc_source.status_revision(url, count)
                first = max(day, cutoff)
                prior = state.get("dc_revisions", {}).get(key)
                refresh = not version or not prior or prior[0] != version or prior[1] > str(first)
                revisions[key] = [version, str(first)]
            # On retry, force only outstanding months of this full run. A
            # failure late in a long DC import must not restart the entire archive.
            force = (full and not state.get("full")) or str(day) in state.get("remaining", {})
            discovery = not saved or saved[0] != url or (count is not None and saved[1] != count)
            if force or discovery or refresh:
                changed[day] = url, count
                if not full and not discovery and key in revisions:
                    starts[key] = revisions[key][1]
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
    month = min(changed)
    layer = changed[month]
    url, count = layer
    first = date.fromisoformat(starts.get(str(month), str(month)))
    split = count > BATCH_ROWS or first != month
    # Keep one large layer per plan. Tiny corrections can still share a lease.
    pending = pending or (
        len(changed) > 1 and (split or sum(n for _, n in changed.values()) > BATCH_ROWS)
    )
    last = dc_source.month_end(month)
    partial = state.get("dc_partial", {})
    if split:
        if partial.get("layer") == list(layer) and partial.get("revision") == revisions.get(
            str(month)
        ):
            first = date.fromisoformat(partial["next"])
        last = min(last, first + 2 * DAY)
        rows = dc_source.ticket_days(url, first, last)
    more_days = last < dc_source.month_end(month)
    if pending or more_days:
        checkpoint = state.copy()
        checkpoint.pop("dc_partial", None)
        if more_days:
            checkpoint["dc_partial"] = dict(
                layer=list(layer), next=str(last + DAY), revision=revisions.get(str(month))
            )
        else:
            changed.pop(month)
            months[str(month)] = list(layer)
        return Download(
            rows if split else washington_dc.fetch_tickets({month: layer}, fresh=True),
            None,
            checkpoint
            | {
                "months": months,
                "dc_revisions": revisions,
                "dc_starts": starts,
                "listed": str(today.replace(day=1)),
                "target_end": str(end),
                "pending": True,
                "remaining": {str(k): list(v) for k, v in changed.items()},
            },
            [(first, last)],
            end,
            pending=True,
            completed_month=(month, count) if split and not more_days else None,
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
        rows if split else washington_dc.fetch_tickets(changed, fresh=True),
        streets,
        {
            "months": months,
            "network": network,
            "history_origin": str(dc_source.FIRST_MONTH),
            "dc_revisions": revisions,
        },
        [(first, last)] if split else [(day, dc_source.month_end(day)) for day in changed],
        end,
        completed_month=(month, count) if split else None,
    )


def contiguous(days):
    ranges = []
    for day in sorted(days):
        if ranges and day.day != 1 and ranges[-1][1] + DAY == day:
            ranges[-1] = ranges[-1][0], day
        else:
            ranges.append((day, day))
    return ranges


def nyc_download(city, full, since, progress=None):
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
    plan = state.get("nyc_inventory", {})
    if not plan and history and previous and (state.get("pending") or not (full or since)):
        if source.fiscal_file(fiscal) in previous and source.versions(list(previous)) == previous:
            if not state.get("pending"):
                return None
            resume = True
    if resume:
        versions = previous
        end = date.fromisoformat(state["target_end"])
        start = end - 363 * DAY
        through = date.fromisoformat(state["through"])
    elif (
        plan
        and source.fiscal_file(fiscal) in plan["versions"]
        and source.versions(list(plan["versions"])) == plan["versions"]
    ):
        versions = plan["versions"]
        end = date.fromisoformat(plan["end"])
        start = end - 363 * DAY
        through = date.fromisoformat(plan["through"])
    else:
        plan = {}
        start, end, versions = source.release(today)
        through = today
        datasets = {source.fiscal_file(y) for y in range(min(source.FISCAL), fiscal + 1)}
        missing = sorted(datasets - versions.keys())
        if missing:
            versions.update(source.versions(missing))
    if end < city.coverage_end:
        raise ImportValidationError("Refusing older coverage")
    if previous.keys() - versions.keys():
        raise ImportValidationError("NYC fiscal file missing from release")
    if any(versions[k] < v for k, v in previous.items()):
        raise ImportValidationError("Stale NYC fiscal release")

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

        target = plan.get("target", {}).copy()
        fiscal_years = {dataset: year for year, dataset in source.FISCAL.items()}
        datasets = sorted(
            versions.keys() - {source.STREETS} - target.keys(),
            key=lambda d: (fiscal_years.get(d, fiscal), d),
        )
        # A single slow file must not discard the rest of the fiscal inventory.
        group = datasets[:1] if len(versions) > 4 else datasets
        if len(group) == 1:
            dataset = group[0]
            if progress:
                progress(f"Checking NYC FY{fiscal_years.get(dataset, fiscal)} inventory")
            target[dataset] = inventory(dataset)
        elif group:
            with ThreadPoolExecutor(max_workers=3) as pool:
                target.update(zip(group, pool.map(inventory, group), strict=True))
        if group and len(versions) > 4:
            plan = dict(versions=versions, target=target, through=str(through), end=str(end))
            return Download(
                (),
                None,
                state | dict(nyc_inventory=plan, pending=True),
                [],
                pending=True,
                label=f"NYC inventory {len(target)}/{len(versions) - 1}",
            )
        changed = set()
        for dataset, current in target.items():
            prior = old.get(dataset, {})
            for key in current.keys() | prior.keys():
                # A weekly update during a long backfill should not restart all
                # completed dates in unchanged fiscal files.
                force = full and (
                    "remaining_dates" not in state or previous.get(dataset) != versions[dataset]
                )
                if force or current.get(key) != prior.get(key):
                    changed.add(key)
        if state.get("pending"):
            changed.update(state.get("remaining_dates", ()))
        source.validate_issue_days(start, end, target, progress)

    # Bound work per transaction, including a full repair or an upgrade from
    # the shorter import. Keep the seed live until the final batch validates.
    counts = {dataset: old.get(dataset, {}).copy() for dataset in target}
    earliest = min(changed, default=None)
    early = earliest is not None and earliest < str(floor)
    selected = set()
    volume = 0
    months = set()
    for day in sorted(changed):
        if (early and day >= str(floor)) or (not early and day[:7] != earliest[:7]):
            break
        size = sum(days.get(day, 0) for days in target.values())
        # Sparse early dates can span centuries. Bound partition creation too.
        months.add(day[:7])
        if selected and (volume + size > 60000 or len(months) > 12):
            break
        volume += size
        selected.add(day)
    if early:
        # Include undated postings only in the first range. Do not reconcile
        # any dates before or after a partially downloaded historical slice.
        first = date.min if "" in selected else date.fromisoformat(min(selected))
        last = date.fromisoformat(max(selected)) if max(selected) else date.min
        ranges = [(first, last)]
    else:
        ranges = contiguous(date.fromisoformat(day) for day in selected)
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
    # Do expensive placement once per completed month, not once per day.
    # A partial month invalidates its cached slice until the last date lands.
    month_done = not remaining or min(remaining)[:7] != earliest[:7]
    if not pending or (month_done and any(a <= end and b >= start for a, b in ranges)):
        if (
            not ranges
            and state.get("network") == network
            and state.get("published")
            and end == city.coverage_end
        ):
            if source.versions(list(versions)) != versions:
                raise ImportValidationError("NYC data changed during inventory")
            return Download((), None, result, [], end)
        source.prune_cache()
        path = source.extract(source.STREETS, source.ROAD_COLUMNS, None, network)
        streets = new_york_city.StreetIndex(
            source.verified_rows(path, source.count(source.STREETS))
        )

    def rows():
        # NYC repeats some records verbatim and can revise a summons in a
        # later fiscal file. Validate all raw rows, but stage one version per
        # number. Newest fiscal file wins, independent of JSON key order.
        years = {source.fiscal_file(y): y for y in range(min(source.FISCAL), fiscal + 1)}
        staged = set()
        for dataset in sorted(counts, key=lambda d: years.get(d, 0), reverse=True):
            seen = {}
            for first, last in ranges:
                for row in source.read_issues(
                    dataset, versions[dataset], first, last, counts[dataset]
                ):
                    if row[2] not in new_york_city.BY_CODE:
                        continue
                    number = row[0]
                    if seen.setdefault(number, row) != row:
                        raise ImportValidationError("Conflicting NYC summons in one fiscal file")
                    if number not in staged:
                        staged.add(number)
                        yield row
        if source.versions(list(versions)) != versions:
            raise ImportValidationError("NYC data changed during download")

    return Download(rows(), streets, result, ranges, end, undated="" in selected, pending=pending)


def inventory_batch(first, end, counts, previous, current):
    """Select one contiguous run of changed days, including disappeared dates."""
    if previous is None:
        last = batch_end(first, end, counts, BATCH_ROWS)
        return first, last, last < end
    changed = sorted(
        date.fromisoformat(day)
        for day in current.keys() | previous.keys()
        if str(first) <= day <= str(end) and previous.get(day) != current.get(day)
    )
    if not changed:
        return None, None, False
    first = stop = changed[0]
    for day in changed[1:]:
        if day != stop + DAY:
            break
        stop = day
    last = batch_end(first, stop, counts, BATCH_ROWS)
    return first, last, last < changed[-1]


def montgomery_download(city=None, full=False):
    """Reconcile only the published fiscal year, preserving earlier county releases."""
    source = montgomery_source
    versions = source.revisions()
    previous = city.archive_state.get("versions", {}) if city else {}
    if any(versions[key] < v for key, v in previous.items()):
        raise ImportValidationError("Stale Montgomery County release")
    state = city.archive_state if city else {}
    resume = previous == versions and state.get("county_next")
    if not full and previous == versions and not state.get("pending"):
        return None
    days = source.inventory()
    start, end = source.coverage(days)
    if city and end < city.coverage_end:
        raise ImportValidationError("Refusing older Montgomery County coverage")
    current = {str(day): n for day, n in days.items()}
    # Placement is part of this archive. A new street or district file
    # requires re-resolving every address, even at unchanged ticket counts.
    baseline = None
    first = start
    if resume and state.get("county_days") == current:
        first = date.fromisoformat(resume)
        baseline = state.get("county_baseline")
    elif (
        not full
        and not state.get("pending")
        and state.get("map_start") == str(start)
        and all(previous.get(k) == versions[k] for k in (source.ROADS, source.DISTRICTS))
    ):
        baseline = state.get("county_days")
    if city:
        first, last, pending = inventory_batch(first, end, days, baseline, current)
    else:
        last, pending = end, False
    if first is None:
        if source.revisions() != versions:
            raise ImportValidationError("Montgomery County changed during inventory")
        return Download((), None, state | {"versions": versions}, [])
    streets = montgomery.StreetIndex(*source.roads())
    if city and len(streets.lines) < 0.9 * city.summary["blocks"]:
        raise ImportValidationError("Bethesda street inventory shrank unexpectedly")
    selected = {day: n for day, n in days.items() if first <= day <= last}
    if not selected and (source.inventory() != days or source.revisions() != versions):
        raise ImportValidationError("Montgomery County changed during inventory")
    result = dict(
        versions=versions,
        map_start=str(start),
        through=str(end),
        expected_rows=sum(days.values()),
        county_days=current,
    )
    if pending:
        result.update(pending=True, county_next=str(last + DAY), county_baseline=baseline)
    return Download(
        streets.features(source.tickets(selected, versions)) if selected else (),
        streets,
        result,
        [(first, last)],
        end,
        pending=pending,
    )


def buffalo_download(city=None, full=False):
    """Reconcile bounded date ranges, retaining completed annual fingerprints."""
    source = buffalo_source
    end = datetime.now(source.ZONE).date().replace(day=1) - DAY
    versions = source.revisions()
    old = city.archive_state if city else {}
    if any(versions[key] < v for key, v in old.get("versions", {}).items()):
        raise ImportValidationError("Stale Buffalo source revision")
    if city and end < city.coverage_end:
        raise ImportValidationError("Refusing older Buffalo coverage")
    same = old.get("versions") == versions and old.get("through") == str(end)
    if same and old.get("pending"):
        days = {date.fromisoformat(d): tuple(n) for d, n in old["inventory"].items()}
    elif same and not full and old.get("history_origin") == str(source.FIRST):
        return None
    else:
        days = source.inventory(source.FIRST if city else end - 363 * DAY, end)
    start = source.coverage(end, days)
    if city and (end - start).days + 1 < city.weeks * 7:
        raise ImportValidationError("Refusing shorter Buffalo coverage")

    # Retire only complete dates. Street geometry is needed only for publication.
    first = end - 363 * DAY
    years = old.get("years", {}).copy()
    if full and not old.get("pending"):
        years.clear()
    if city:
        first = max(source.FIRST, date(first.year, 1, 1))
        for year in range(source.FIRST.year, first.year):
            low, high = date(year, 1, 1), date(year, 12, 31)
            history = {d: n for d, n in days.items() if low <= d <= high}
            if not history:
                raise ImportValidationError("Missing Buffalo archive year")
            digest = fingerprint((str(d), history[d]) for d in sorted(history))
            if years.get(str(year)) == digest:
                continue
            cursor = old.get("buffalo_next")
            if same and cursor and low <= date.fromisoformat(cursor) <= high:
                low = date.fromisoformat(cursor)
            last = batch_end(low, high, {d: n[0] for d, n in history.items()}, BATCH_ROWS)
            if last == high:
                years[str(year)] = digest
            return Download(
                source.tickets(low, last, history, versions),
                None,
                old
                | dict(
                    pending=True,
                    versions=versions,
                    through=str(end),
                    years=years,
                    inventory={str(d): n for d, n in days.items()},
                    network=None,
                    buffalo_next=str(last + DAY),
                ),
                [(low, last)],
                pending=True,
            )

    recent = {d: n for d, n in days.items() if d >= first}
    counts = {str(d): list(n) for d, n in recent.items()}
    if same and old.get("pending") and old.get("buffalo_next"):
        first = max(first, date.fromisoformat(old["buffalo_next"]))
    if city:
        first, last, pending = inventory_batch(
            first,
            end,
            {d: n[0] for d, n in recent.items()},
            None if full else old.get("counts"),
            counts,
        )
    else:
        last, pending = end, False
    if first is None:
        if source.revisions() != versions:
            raise ImportValidationError("Buffalo changed during inventory")
        if (
            not old.get("pending")
            and old.get("network") == versions[source.ROADS]
            and old.get("through") == str(end)
        ):
            return Download((), None, old | {"versions": versions}, [])
    if pending:
        return Download(
            source.tickets(first, last, recent, versions),
            None,
            old
            | dict(
                pending=True,
                versions=versions,
                through=str(end),
                years=years,
                inventory={str(d): n for d, n in days.items()},
                network=None,
                buffalo_next=str(last + DAY),
            ),
            [(first, last)],
            pending=True,
        )
    network = buffalo.StreetIndex(source.roads())
    if city and len(network.blocks) < 0.95 * city.summary["blocks"]:
        raise ImportValidationError("Buffalo road inventory shrank unexpectedly")
    return Download(
        source.tickets(first, last, recent, versions) if first else (),
        network,
        dict(
            versions=versions,
            years=years,
            history_origin=str(source.FIRST),
            expected_rows=sum(n[0] for n in days.values()),
            counts=counts,
            through=str(end),
            map_start=str(start),
            network=versions[source.ROADS],
        ),
        [(first, last)] if first else [],
        end,
    )


# Include the placement rules in the cache key even when Finance and the
# centerline geometry have not changed since the last published map.
BALTIMORE_NETWORK = "baltimore-v2:"


def baltimore_streets(state):
    roads = list(baltimore_source.roads())
    state["network"] = BALTIMORE_NETWORK + fingerprint(roads)
    return baltimore_archive.StreetIndex(roads)


def baltimore_download(city, full):
    """Checkpoint whole local dates. Re-read late postings on every nightly release."""
    state = city.archive_state.copy()
    version = baltimore_source.revision()
    if version < state.get("version", 0):
        raise ImportValidationError("Stale Baltimore release")
    if (
        not full
        and state.get("published")
        and not state.get("pending")
        and version == state["version"]
        and "status_days" in state
        and state["status_days"] == city.ticket_status_lookback_days
    ):
        if state.get("network", "").startswith(BALTIMORE_NETWORK):
            return None
        streets = baltimore_streets(state)
        return Download((), streets, state, [], end=date.fromisoformat(state["through"]) - DAY)
    if state.get("pending") and version == state["version"]:
        through = date.fromisoformat(state["through"])
    else:
        origin, through = baltimore_source.coverage()
        if state.get("through") and through < date.fromisoformat(state["through"]):
            raise ImportValidationError("Baltimore coverage moved backwards")
        if state.get("pending"):
            # A different release can also change already committed batches.
            # Finish the cursor, then recheck the window on the next sync.
            state.pop("status_days", None)
        else:
            first = origin
            state.pop("older_ranges", None)
            state["status_days"] = city.ticket_status_lookback_days
            if state.get("published") and not full:
                first = date.fromisoformat(state["through"])
                if cutoff := status_start(city):
                    first = min(first, cutoff)
                if first > origin:
                    corrections = older_ranges(
                        city, origin, first, baltimore_source.older_counts(first)
                    )
                    state["older_ranges"] = [[str(a), str(b)] for a, b in corrections]
                first = max(origin, first)
            elif state.get("stats"):
                # Include the old edge even when the source no longer lists those tickets.
                months = [date.fromisoformat(m) for m in state["stats"] if m != "undated"]
                if months:
                    first = min(origin, min(months))
            state["next_date"] = str(first)
    if state.get("older_ranges"):
        corrections = state["older_ranges"].copy()
        first, last = map(date.fromisoformat, corrections.pop(0))
        state.update(version=version, through=str(through), older_ranges=corrections, pending=True)
        return Download(
            baltimore_source.tickets(first, last, False, version),
            None,
            state,
            [(first, last)],
            pending=True,
        )
    state.pop("older_ranges", None)
    first = date.fromisoformat(state["next_date"])
    last = min(first + 89 * DAY, through)
    pending = last < through
    state.update(version=version, through=str(through), pending=pending)
    streets = None
    if pending:
        state["next_date"] = str(last + DAY)
    else:
        state.pop("next_date")
        state.pop("full", None)
        streets = baltimore_streets(state)
    return Download(
        baltimore_source.tickets(first, last, not pending, version),
        streets,
        state,
        [(first, last)],
        end=through - DAY if not pending else None,
        undated=not pending,
        pending=pending,
    )
