"""Plan authoritative, bounded downloads before taking the city write lock."""

import hashlib
import json
from collections.abc import Iterable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from datetime import date, datetime, timedelta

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
        if (
            old
            and not full
            and not state.get("remaining")
            and state.get("history_origin") == str(origin)
        ):
            # Always cover gaps since the last release, even after a long outage.
            floor = date.fromisoformat(max(old))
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
        for day, (url, count) in layers.items():
            saved = old.get(str(day))
            # On retry, force only outstanding months of this full run. A
            # failure late in a long DC import must not restart the entire archive.
            force = (full and not state.get("full")) or str(day) in state.get("remaining", {})
            if force or not saved or saved[0] != url or (count is not None and saved[1] != count):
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
    month = min(changed)
    layer = changed[month]
    url, count = layer
    split = count > BATCH_ROWS
    # Keep one large layer per plan. Tiny corrections can still share a lease.
    pending = pending or (len(changed) > 1 and sum(n for _, n in changed.values()) > BATCH_ROWS)
    first, last = month, dc_source.month_end(month)
    partial = state.get("dc_partial", {})
    if split:
        if partial.get("layer") == list(layer):
            first = date.fromisoformat(partial["next"])
        last = min(last, first + 2 * DAY)
        rows = dc_source.ticket_days(url, first, last)
    more_days = last < dc_source.month_end(month)
    if pending or more_days:
        checkpoint = state.copy()
        checkpoint.pop("dc_partial", None)
        if more_days:
            checkpoint["dc_partial"] = dict(layer=list(layer), next=str(last + DAY))
        else:
            changed.pop(month)
            months[str(month)] = list(layer)
        return Download(
            rows if split else washington_dc.fetch_tickets({month: layer}, fresh=True),
            None,
            checkpoint
            | {
                "months": months,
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
        {"months": months, "network": network, "history_origin": str(dc_source.FIRST_MONTH)},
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
    streets = montgomery.StreetIndex(*source.roads())
    if city and len(streets.lines) < 0.9 * city.summary["blocks"]:
        raise ImportValidationError("Bethesda street inventory shrank unexpectedly")
    first = (
        date.fromisoformat(resume)
        if resume and state.get("county_days") == {str(day): n for day, n in days.items()}
        else start
    )
    last = batch_end(first, end, days, BATCH_ROWS) if city else end
    selected = {day: n for day, n in days.items() if first <= day <= last}
    extra = {}
    if last < end:
        extra = dict(
            pending=True,
            county_next=str(last + DAY),
            county_days={str(day): n for day, n in days.items()},
        )
    return Download(
        streets.features(source.tickets(selected, versions)),
        streets,
        dict(
            versions=versions,
            map_start=str(start),
            through=str(end),
            expected_rows=sum(days.values()),
            **extra,
        ),
        [(first, last)],
        end,
        pending=last < end,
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
    # Always revisit the last closed month, plus any earlier daily corrections.
    if not full and old.get("counts"):
        changed = [d for d in recent if old["counts"].get(str(d)) != counts[str(d)]]
        changed.extend(
            date.fromisoformat(d) for d in old["counts"] if d >= str(first) and d not in counts
        )
        first = min([end.replace(day=1), *changed])
    if same and old.get("pending") and old.get("buffalo_next"):
        first = max(first, date.fromisoformat(old["buffalo_next"]))
    last = batch_end(first, end, {d: n[0] for d, n in recent.items()}, BATCH_ROWS) if city else end
    if last < end:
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
        source.tickets(first, last, recent, versions),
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
        [(first, end)],
        end,
    )


def baltimore_download(city, full):
    """Checkpoint whole local dates. Re-read late postings on every nightly release."""
    state = city.archive_state.copy()
    version = baltimore_source.revision()
    if version < state.get("version", 0):
        raise ImportValidationError("Stale Baltimore release")
    if state.get("pending") and version == state["version"]:
        through = date.fromisoformat(state["through"])
    else:
        origin, through = baltimore_source.coverage()
        if state.get("through") and through < date.fromisoformat(state["through"]):
            raise ImportValidationError("Baltimore coverage moved backwards")
        if not state.get("pending"):
            first = origin
            if state.get("published") and not full:
                first = min(through, date.fromisoformat(state["through"])) - 34 * DAY
            elif state.get("stats"):
                # Include the old edge even when the source no longer lists those tickets.
                months = [date.fromisoformat(m) for m in state["stats"] if m != "undated"]
                if months:
                    first = min(origin, min(months))
            state["next_date"] = str(first)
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
        roads = list(baltimore_source.roads())
        state["network"] = fingerprint(roads)
        streets = baltimore_archive.StreetIndex(roads)
    return Download(
        baltimore_source.tickets(first, last, not pending, version),
        streets,
        state,
        [(first, last)],
        end=through - DAY if not pending else None,
        undated=not pending,
        pending=pending,
    )
