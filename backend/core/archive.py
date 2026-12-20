"""Incremental public ticket archive and rolling 52-week activity maps."""

import gzip
import json
from datetime import date, timedelta
from tempfile import TemporaryFile

from django.conf import settings
from django.db import IntegrityError, connection, transaction
from django.db.models import Count, Max, Min, Q
from django.db.models.functions import TruncMonth
from django.utils import timezone
from psycopg.types.json import Jsonb

from . import leaderboards, map_delta
from .import_errors import ImportValidationError
from .models import ActivitySlice, City, PublicViolation
from .partitions import prepare_months
from .providers import (
    IMPORTERS,
    STATUS_FIELDS,
    STREET_MAPS,
    baltimore_archive,
    buffalo,
    dc_source,
    denver,
    montgomery,
    new_york_city,
    nyc_source,
    status_defaults,
    syracuse,
    washington_dc,
)
from .providers.issuers import identifier, officer_fields, ticket_details
from .providers.rollups import Activity
from .public_imports import (
    DAY,
    baltimore_download,
    buffalo_download,
    dc_download,
    montgomery_download,
    nyc_download,
    status_start,
    syracuse_download,
)
from .schedule import next_night
from .snapshots import prepare, publish


def scoped(ranges, undated):
    if ranges is None:
        return "TRUE", []
    clauses = ["saved.issued_on IS NULL"] if undated else []
    args = []
    for start, end in ranges:
        clauses.append("saved.issued_on BETWEEN %s AND %s")
        args.extend((start, end))
    return "(" + " OR ".join(clauses or ["FALSE"]) + ")", args


def preserve_status(cursor, city, match, args, cutoff):
    """Discovery can overlap old, corrected or undated records. Keep their
    archived outcome in both representations before computing the map delta.
    A number absent from the archive always retains its incoming status.
    """
    key = STATUS_FIELDS[city.pk]
    cursor.execute(
        f"""
        UPDATE incoming i SET status=saved.status,
            feature=CASE WHEN saved.feature->'attributes' ? %s
                THEN jsonb_set(i.feature, ARRAY['attributes', %s], saved.feature->'attributes'->%s)
                ELSE i.feature #- ARRAY['attributes', %s] END
        FROM core_violationkey k JOIN core_publicviolation saved
          ON saved.id=k.id AND saved.city_id=k.city_id
        WHERE k.city_id=%s AND k.ticket_number=i.number AND {match}
          AND (i.issued_on >= %s::date) IS NOT TRUE
          AND (i.status IS DISTINCT FROM saved.status OR
               i.feature->'attributes'->%s IS DISTINCT FROM saved.feature->'attributes'->%s)
        """,
        [key, key, key, key, city.pk, *args, cutoff, key, key],
    )


def merge_feed(city, provider, stream, *, ranges=None, undated=False, full=False):
    """Reconcile only authoritative ranges. Preserve IDs across date corrections."""
    with connection.cursor() as cursor:
        cursor.execute("""
            CREATE TEMP TABLE incoming (
                number text PRIMARY KEY, issued_on date, status text, feature jsonb NOT NULL,
                badge_number text, officer_id text
            ) ON COMMIT DROP
        """)
        try:
            with connection.wrap_database_errors, cursor.copy("COPY incoming FROM STDIN") as copy:
                for line in stream:
                    feature = json.loads(line)
                    number, day, status = provider.identify(feature)
                    if not isinstance(number, str) or not number.strip():
                        raise ImportValidationError("Missing source ticket number")
                    if provider is new_york_city:
                        # Keep the ten-field map record compatible with earlier imports.
                        badge = None
                        officer = None
                        if len(feature) == nyc_source.ISSUE_WIDTH:
                            officer = identifier(feature.pop())
                        elif len(feature) != nyc_source.ISSUE_WIDTH - 1:
                            raise ImportValidationError("Unexpected NYC issue columns")
                    else:
                        fields = officer_fields(feature["attributes"])
                        badge, officer = fields.get("badge_number"), fields.get("officer_id")
                        if fields:
                            feature["attributes"] = ticket_details(feature["attributes"])
                    copy.write_row((number, day, status, Jsonb(feature), badge, officer))
        except IntegrityError as exc:
            if provider in (washington_dc, new_york_city, montgomery, buffalo, baltimore_archive):
                raise ImportValidationError("Duplicate ticket in municipal download") from exc
            raise
        cursor.execute("ANALYZE incoming")
        prepare_months(cursor)
        where, args = scoped(ranges, undated)
        cursor.execute(f"SELECT 1 FROM incoming saved WHERE ({where}) IS NOT TRUE LIMIT 1", args)
        if cursor.fetchone():
            raise ImportValidationError("Ticket outside requested range")
        cursor.execute(
            """
            SELECT DISTINCT nullif(k.route, '-infinity'::date)
            FROM incoming i JOIN core_violationkey k ON k.city_id=%s AND k.ticket_number=i.number
            WHERE k.route <> coalesce(i.issued_on, '-infinity'::date)
        """,
            [city.pk],
        )
        moved = [row[0] for row in cursor]
        match, match_args = where, args
        if moved:
            match = f"({where} OR saved.issued_on = ANY(%s) OR saved.issued_on IS NULL)"
            match_args = [*args, [d for d in moved if d is not None]]
        if not full and city.pk in STATUS_FIELDS:
            cutoff = status_start(city)
            if not cutoff or undated or ranges is None or any(a < cutoff for a, _ in ranges):
                preserve_status(cursor, city, match, match_args, cutoff)
        map_delta.journal(cursor, city, where, args, moved)
        # Retiring missing tickets is safe only where the entire source was read.
        cursor.execute(
            f"""
            UPDATE core_publicviolation saved SET in_feed=false, updated_at=now()
            WHERE saved.city_id=%s AND saved.in_feed AND {where}
              AND NOT EXISTS (SELECT 1 FROM incoming i WHERE i.number=saved.ticket_number)
        """,
            [city.pk, *args],
        )
        cursor.execute(
            """
            INSERT INTO core_violationkey AS k (city_id, ticket_number, route)
            SELECT %s, number, coalesce(issued_on, '-infinity'::date) FROM incoming
            ON CONFLICT (city_id,ticket_number) DO UPDATE SET route=excluded.route
            WHERE k.route IS DISTINCT FROM excluded.route
        """,
            [city.pk],
        )
        args = match_args
        cursor.execute(
            f"""
            MERGE INTO core_publicviolation AS saved
            USING (
                SELECT k.id, k.city_id, i.* FROM incoming i
                JOIN core_violationkey k ON k.ticket_number=i.number AND k.city_id=%s
            ) AS src ON saved.id=src.id AND saved.city_id=%s AND {match}
            WHEN MATCHED AND (NOT saved.in_feed OR saved.feature IS DISTINCT FROM src.feature
                OR (src.badge_number IS NOT NULL AND saved.badge_number IS DISTINCT FROM src.badge_number)
                OR (src.officer_id IS NOT NULL AND saved.officer_id IS DISTINCT FROM src.officer_id)
                OR saved.issued_on IS DISTINCT FROM src.issued_on OR saved.status IS DISTINCT FROM src.status)
                THEN UPDATE SET issued_on=src.issued_on,status=src.status,feature=src.feature,
                    badge_number=coalesce(src.badge_number,saved.badge_number),
                    officer_id=coalesce(src.officer_id,saved.officer_id),
                    in_feed=true,updated_at=now()
            WHEN NOT MATCHED BY TARGET THEN
                INSERT (id,city_id,ticket_number,issued_on,status,feature,badge_number,officer_id,
                        in_feed,first_seen,updated_at)
                VALUES (src.id,src.city_id,src.number,src.issued_on,src.status,src.feature,
                        src.badge_number,src.officer_id,true,now(),now())
        """,
            [city.pk, city.pk, *args],
        )
        cursor.execute("DROP TABLE incoming")
        leaderboards.refresh_days(city.pk, provider, match, args)
        return moved


def history(city, batch, moved):
    """Recount touched partitions only, including the old side of a moved ticket."""
    stats = city.archive_state.get("stats", {}).copy()
    archive = PublicViolation.objects.filter(city=city)
    if stats and batch.ranges is not None:
        changed = Q(pk__in=[])
        for first, last in batch.ranges:
            changed |= Q(issued_on__range=(first.replace(day=1), dc_source.month_end(last)))
        for day in moved:
            if day:
                changed |= Q(issued_on__range=(day.replace(day=1), dc_source.month_end(day)))
        if batch.undated or None in moved:
            changed |= Q(issued_on=None)
        archive = archive.filter(changed)
        for key in list(stats):
            if key == "undated":
                if batch.undated or None in moved:
                    del stats[key]
            elif affected(
                date.fromisoformat(key), dc_source.month_end(date.fromisoformat(key)), batch, moved
            ):
                del stats[key]
    else:
        stats.clear()
    active = Q(in_feed=True)
    for row in archive.values(month=TruncMonth("issued_on")).annotate(
        retained=Count("*"),
        published=Count("id", filter=active),
        first=Min("issued_on", filter=active),
        last=Max("issued_on", filter=active),
    ):
        stats[str(row["month"] or "undated")] = [
            row["retained"],
            row["published"],
            row["first"] and str(row["first"]),
            row["last"] and str(row["last"]),
        ]
    batch.state["stats"] = stats
    return dict(
        retained=sum(v[0] for v in stats.values()),
        published=sum(v[1] for v in stats.values()),
        first_issued=min((v[2] for v in stats.values() if v[2]), default=None),
        last_issued=max((v[3] for v in stats.values() if v[3]), default=None),
        outcomes="all",
    )


def affected(start, end, batch, moved):
    return (
        batch.ranges is None
        or any(a <= end and b >= start for a, b in batch.ranges)
        or any(day and start <= day <= end for day in moved)
    )


def summarize(city, provider, batch, start, end, moved):
    """Resolve only changed or newly clipped months against the street network."""
    slices = ActivitySlice.objects.filter(city=city)
    if city.archive_state.get("network") != batch.state.get("network"):
        slices.delete()
    else:
        for pk, first, last in slices.values_list("pk", "start", "end"):
            if first < start or last > end or affected(first, last, batch, moved):
                slices.filter(pk=pk).delete()
    if batch.streets is None:
        return
    network = syracuse.index(batch.streets) if provider is syracuse else batch.streets
    totals = Activity(end)
    first = start
    while first <= end:
        last = min(dc_source.month_end(first), end)
        if batch.pending and not affected(first, last, batch, moved):
            first = last + DAY
            continue
        cached = slices.filter(start=first, end=last).first()
        if cached is None:
            features = (
                PublicViolation.objects.filter(
                    city=city, in_feed=True, issued_on__range=(first, last)
                )
                .values_list("feature", flat=True)
                .iterator(chunk_size=2000)
            )
            partial = provider.summarize(network, features, first, last)
            cached, _ = ActivitySlice.objects.update_or_create(
                city=city, start=first, defaults={"end": last, "totals": partial.encode()}
            )
        if not batch.pending:
            totals.include(cached.totals)
        first = last + DAY
    return totals


def rebuild(city, provider, batch, moved, counts):
    end = batch.end
    if provider is montgomery:
        # A county release is a complete fiscal year, without hourly masks.
        start = date.fromisoformat(batch.state["map_start"])
        features = (
            PublicViolation.objects.filter(city=city, in_feed=True, issued_on__range=(start, end))
            .values_list("feature", flat=True)
            .iterator(chunk_size=2000)
        )
        snapshot, report = provider.build(
            batch.streets, features, start, end, batch.state["versions"]
        )
        if report["rows"] != batch.state["expected_rows"]:
            raise ImportValidationError("Montgomery County archive count differs from the release")
        values, blocks = prepare(city.pk, snapshot)
        summary = values["summary"]
        summary["placement"] = report
        summary["history"] = counts | dict(
            window_total=report["rows"], window_unmapped=report["rows"] - report["mapped"]
        )
        publish(city.pk, (values, blocks))
        return summary
    if provider is syracuse:
        if not counts["last_issued"]:
            raise ImportValidationError("Missing Syracuse issue dates")
        latest = date.fromisoformat(counts["last_issued"])
        batch.state["through"] = str(latest)
        end = latest - DAY
        if latest - date.fromisoformat(counts["first_issued"]) < timedelta(weeks=52):
            raise ImportValidationError("Source does not span the required history")
    start = (
        date.fromisoformat(batch.state["map_start"])
        if provider is buffalo
        else end - timedelta(days=363)
    )
    if (
        city.coverage_end == end
        and city.coverage_start == start
        and city.archive_state.get("network") == batch.state["network"]
        and "baseline" in city.atlas
        and "history" in city.summary
        and not city.archive_state.get("pending")
        and not affected(start, end, batch, moved)
    ):
        # Historical corrections outside the map need no geometry or block writes.
        summary = city.summary
        summary["history"].update(counts)
        city.save(update_fields=["summary"])
        return summary
    if provider is buffalo and counts["published"] != batch.state["expected_rows"]:
        raise ImportValidationError("Buffalo archive disagrees with the source inventory")
    if (
        "baseline" in city.atlas
        and city.atlas["baseline"]["network"] == batch.state.get("network")
        and end >= city.coverage_end
        and (end - start).days + 1 == city.weeks * 7
    ):
        return map_delta.update(city, provider, batch, counts, start, end)
    totals = summarize(city, provider, batch, start, end, moved)
    if provider is new_york_city:
        snapshot, report = provider.build(batch.streets, totals, start, end)
        provider.validate_release(report)
        report.update(blocks=len(batch.streets.blocks), coverage_end=str(end))
        if "counts" in batch.state:
            report["rows"] = sum(
                n
                for days in batch.state["counts"].values()
                for day, n in days.items()
                if str(start) <= day <= str(end)
            )
            report["methods"]["excluded_code"] = report["rows"] - report["eligible"]
    elif provider is buffalo:
        # Uniqueness within one download cannot detect a summons repeated in
        # another year. Compare all active records with the city inventory.
        if counts["published"] != batch.state["expected_rows"]:
            raise ImportValidationError("Buffalo archive disagrees with the source inventory")
        snapshot, report = buffalo.build(batch.streets, totals, start, end, batch.state["versions"])
        report.pop("daily")
    elif provider is washington_dc:
        report = {}
        snapshot = provider.build(batch.streets, totals, start, end, report)
        if report["mapped"] < totals.rows * 0.70 or len(report["quadrants"]) != 4:
            raise ImportValidationError("DC placement coverage below publication threshold")
    else:
        snapshot = provider.build(batch.streets, totals, start, end)
    values, blocks = prepare(city.pk, snapshot, evidence=totals)
    summary = values["summary"]
    if provider in (new_york_city, buffalo):
        summary["placement"] = report
    summary["history"] = counts | dict(
        window_total=totals.rows, window_unmapped=totals.rows - summary["tickets"]
    )
    publish(
        city.pk, (values, blocks), baseline=map_delta.baseline(totals, batch.state.get("network"))
    )
    return summary


def synchronize(code, claim=None, *, full=False, since=None, progress=None):
    """Manual loads finish all batches. Workers yield after a verified batch."""
    if full and code in STREET_MAPS:
        # Check the lease again after validation before replacing any blocks.
        if claim and not City.objects.filter(pk=code, lease=claim).exists():
            return None
        with gzip.open(settings.BASE_DIR / "seeds" / STREET_MAPS[code], "rb") as source:
            prepared = prepare(code, json.load(source))
        with transaction.atomic():
            city = City.objects.select_for_update().only("lease").get(pk=code)
            if claim and str(city.lease) != claim:
                return None
            publish(code, prepared)
            now = timezone.now()
            City.objects.filter(pk=code).update(
                lease=None,
                failures=0,
                last_success=now,
                import_status="",
                admin_requested_at=None,
                next_check=now,
            )
        return prepared[0]["summary"]
    while True:
        result = sync_batch(code, claim, full, since, progress)
        if not result or not result.get("pending") or claim:
            return result


def sync_batch(code, claim, full, since, progress=None):
    provider = IMPORTERS[code]
    current = City.objects.defer("snapshot").filter(pk=code).first()
    if claim and (not current or str(current.lease) != claim):
        return None
    # An upgraded installation may have years of tickets but no daily summaries.
    # Finish one month per worker lease, without downloading the archive again.
    if current and (missing := leaderboards.missing_months(current)):
        label = f"rankings {missing[0]:%Y-%m}"
        if progress:
            progress(label)
        with transaction.atomic():
            city = City.objects.select_for_update().defer("snapshot").get(pk=code)
            if claim and str(city.lease) != claim:
                return None
            if city.archive_state != current.archive_state:
                raise ImportValidationError("Archive changed during leaderboard backfill, retry")
            leaderboards.refresh_month(code, provider, missing[0])
            if missing[0] in leaderboards.missing_months(city):
                raise ImportValidationError("Daily counts disagree with the municipal archive")
            if len(missing) == 1 and not city.archive_state.get("pending"):
                leaderboards.publish_leaderboards(code, provider)
            City.objects.filter(pk=code).update(
                lease=None, next_check=timezone.now(), failures=0, import_status=f"Saved {label}"
            )
            return {"pending": True, "batch": label}
    # A partial nightly plan can omit unchanged ranges. Start a full plan from
    # the beginning, then resume only its own checkpoints on subsequent leases.
    previous_state = current.archive_state if current else {}
    if full and previous_state.get("pending") and not previous_state.get("full"):
        current.archive_state = previous_state.copy()
        current.archive_state.pop("pending")
        for key in (
            "remaining",
            "dc_partial",
            "dc_starts",
            "dc_revisions",
            "buffalo_next",
            "county_next",
            "nyc_inventory",
            "remaining_dates",
        ):
            current.archive_state.pop(key, None)
    if provider is denver:
        # This source has no individual tickets to reconcile or rank.
        snapshot, versions = denver.download(previous_state.get("versions"), full)
        prepared = prepare(code, snapshot) if snapshot else None
        batch = None
    elif provider is new_york_city:
        batch = nyc_download(current, full, since, progress=progress)
    elif provider is baltimore_archive:
        batch = baltimore_download(current, full)
    elif provider is montgomery:
        batch = montgomery_download(current, full)
    elif provider is buffalo:
        batch = buffalo_download(current, full)
    elif provider is washington_dc:
        batch = dc_download(current, full, since)
    else:
        batch = syracuse_download(current, full)

    # Finish and verify the municipal download before taking a city lock.
    with TemporaryFile(mode="w+t", encoding="utf-8") as stream:
        if batch:
            label = batch.describe()
            if progress:
                progress(f"Downloading {label}")
            for feature in batch.rows:
                stream.write(json.dumps(feature, allow_nan=False, separators=(",", ":")) + "\n")
            stream.seek(0)
            if progress:
                progress(f"Reconciling {label}")
        with transaction.atomic():
            city = City.objects.select_for_update().defer("snapshot").filter(pk=code).first()
            if claim and (not city or str(city.lease) != claim):
                return None
            if city and (
                not current
                or city.revision != current.revision
                or city.archive_state != previous_state
                or city.admin_requested_at != current.admin_requested_at
                or city.ticket_status_lookback_days != current.ticket_status_lookback_days
            ):
                raise ImportValidationError("City changed during download, retry")
            if not city:
                if current or provider not in (washington_dc, montgomery):
                    raise ImportValidationError("Initialize city before importing")
                if batch.pending or provider is montgomery:
                    seed_name = "montgomery-county" if provider is montgomery else "washington-dc"
                    path = settings.BASE_DIR / "seeds" / f"{seed_name}.json.gz"
                    with gzip.open(path, "rb") as seed:
                        publish(code, prepare(code, json.load(seed)))
                    city = City.objects.defer("snapshot").get(pk=code)
                else:
                    snapshot = provider.build(
                        batch.streets, map(json.loads, stream), batch.end - 363 * DAY, batch.end
                    )
                    values, _ = prepare(code, snapshot)
                    values["revision"] = ""
                    city = City.objects.create(code=code, **values, **status_defaults(code))
                    stream.seek(0)
            summary = city.summary
            if provider is denver and prepared:
                values, blocks = prepared
                if len(blocks) < city.summary["blocks"] * 0.9:
                    raise ImportValidationError("Denver street inventory shrank unexpectedly")
                if (
                    values["summary"]["scheduled_blocks"]
                    < city.summary.get("scheduled_blocks", 0) * 0.9
                ):
                    raise ImportValidationError("Denver sweeping coverage shrank unexpectedly")
                publish(code, prepared)
                summary = values["summary"]
                city.archive_state = {"versions": versions, "published": True}
            if batch:
                moved = []
                if batch.ranges != []:
                    moved = merge_feed(
                        city,
                        provider,
                        stream,
                        ranges=batch.ranges,
                        undated=batch.undated,
                        full=full,
                    )
                if provider is montgomery and any(
                    not day or not date.fromisoformat(batch.state["map_start"]) <= day <= batch.end
                    for day in moved
                ):
                    raise ImportValidationError(
                        "Montgomery County ticket number reused across fiscal years"
                    )
                counts = history(city, batch, moved)
                if batch.completed_month:
                    month, expected = batch.completed_month
                    if batch.state["stats"].get(str(month), [0, 0])[1] != expected:
                        raise ImportValidationError(
                            "DC archive count differs from monthly inventory"
                        )
                if batch.pending:
                    if full:
                        batch.state["full"] = True
                    # Resolve this month now. The final batch only combines
                    # completed summaries and validates the finished map.
                    if batch.end is not None and provider is not montgomery:
                        summarize(city, provider, batch, batch.end - 363 * DAY, batch.end, moved)
                    City.objects.filter(pk=code).update(
                        archive_state=batch.state,
                        lease=None,
                        failures=0,
                        next_check=timezone.now(),
                        import_status=f"Saved {label}",
                    )
                    return {"pending": True, "history": counts, "batch": label}
                if batch.streets is not None:
                    summary = rebuild(city, provider, batch, moved, counts)
                elif "history" in summary:
                    summary["history"].update(counts)
                    city.save(update_fields=["summary"])
                batch.state["published"] = True
                city.archive_state = batch.state
                leaderboards.publish_leaderboards(code, provider)
            now = timezone.now()
            # A concurrent incremental command cannot consume a requested full run.
            outstanding = city.admin_requested_at if not full else None
            City.objects.filter(pk=code).update(
                archive_state=city.archive_state,
                lease=None,
                failures=0,
                last_success=now,
                import_status="",
                admin_requested_at=outstanding,
                next_check=now if outstanding else next_night(now, city.timezone),
            )
            return summary
