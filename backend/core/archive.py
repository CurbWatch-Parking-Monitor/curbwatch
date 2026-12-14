"""Reconcile full municipal feeds, then publish a rolling window from PostgreSQL."""

import json
from datetime import timedelta
from tempfile import TemporaryFile

from django.db import connection, transaction
from django.db.models import Max, Min
from django.utils import timezone
from psycopg.types.json import Jsonb

from .models import City, PublicViolation
from .partitions import prepare_months
from .providers import IMPORTERS
from .schedule import next_night
from .snapshots import prepare, publish


def merge_feed(city, provider, stream):
    # COPY keeps memory bounded. A repeated ticket number fails the staging PK
    # before any active record changes. ArcGIS ObjectId may change on re-export.
    with connection.cursor() as cursor:
        cursor.execute("""
            CREATE TEMP TABLE incoming (
                number text PRIMARY KEY, issued_on date, status text, feature jsonb NOT NULL
            ) ON COMMIT DROP
        """)
        with connection.wrap_database_errors, cursor.copy("COPY incoming FROM STDIN") as copy:
            for line in stream:
                feature = json.loads(line)
                number, day, status = provider.identify(feature)
                if not isinstance(number, str) or not number.strip():
                    raise ValueError("Missing source ticket number")
                copy.write_row((number, day, status, Jsonb(feature)))
        cursor.execute("ANALYZE incoming")
        prepare_months(cursor)
        # The city row lock serializes syncs. The registry's unique key spans
        # every partition, even when a corrected issue date crosses a month.
        cursor.execute(
            """
            INSERT INTO core_violationkey AS k (city_id, ticket_number, route)
            SELECT %s, number, coalesce(issued_on, '-infinity'::date) FROM incoming
            ON CONFLICT (city_id,ticket_number) DO UPDATE SET route=excluded.route
            WHERE k.route IS DISTINCT FROM excluded.route
        """,
            [city.pk],
        )
        cursor.execute(
            """
            MERGE INTO core_publicviolation AS saved
            USING (
                SELECT k.id, k.city_id, i.* FROM incoming i
                JOIN core_violationkey k ON k.ticket_number=i.number AND k.city_id=%s
            ) AS src ON saved.id=src.id AND saved.city_id=%s
            WHEN MATCHED AND (NOT saved.in_feed OR saved.feature IS DISTINCT FROM src.feature
                OR saved.issued_on IS DISTINCT FROM src.issued_on OR saved.status IS DISTINCT FROM src.status)
                THEN UPDATE SET issued_on=src.issued_on,status=src.status,feature=src.feature,
                    in_feed=true,updated_at=now()
            WHEN NOT MATCHED BY TARGET THEN
                INSERT (id,city_id,ticket_number,issued_on,status,feature,in_feed,first_seen,updated_at)
                VALUES (src.id,src.city_id,src.number,src.issued_on,src.status,src.feature,true,now(),now())
            WHEN NOT MATCHED BY SOURCE AND saved.city_id=%s AND saved.in_feed THEN
                UPDATE SET in_feed=false,updated_at=now()
        """,
            [city.pk, city.pk, city.pk],
        )
        cursor.execute("DROP TABLE incoming")


def rebuild(city, provider, streets):
    archive = PublicViolation.objects.filter(city=city)
    active = archive.filter(in_feed=True)
    bounds = active.aggregate(first=Min("issued_on"), last=Max("issued_on"))
    first, last = bounds["first"], bounds["last"]
    duration = timedelta(weeks=provider.WEEKS)
    if not first or last - first < duration:
        raise ValueError("Source does not span the required history")
    # The newest day can still be partial. Preserve it in the archive.
    start, end = last - duration, last - timedelta(days=1)
    window = active.filter(issued_on__range=(start, end))
    features = (
        window.order_by("ticket_number").values_list("feature", flat=True).iterator(chunk_size=2000)
    )
    values, blocks = prepare(city.pk, provider.build(streets, features, start, end))
    window_count = window.count()
    summary = values["summary"]
    summary["history"] = {
        "retained": archive.count(),
        "published": active.count(),
        "first_issued": first.isoformat(),
        "last_issued": last.isoformat(),
        "window_total": window_count,
        "window_unmapped": window_count - summary["tickets"],
        "outcomes": "all",
    }
    publish(city.pk, (values, blocks))
    return summary


def synchronize(code, claim=None):
    provider = IMPORTERS[code]
    revision = City.objects.values_list("revision", flat=True).get(pk=code)
    streets = provider.fetch_streets()
    # Finish network I/O, including the last consistency check, before locking.
    with TemporaryFile(mode="w+t", encoding="utf-8") as stream:
        for feature in provider.fetch_tickets():
            stream.write(json.dumps(feature, allow_nan=False, separators=(",", ":")) + "\n")
        stream.seek(0)
        with transaction.atomic():
            city = City.objects.select_for_update().defer("snapshot").get(pk=code)
            if claim and str(city.lease) != claim:
                return None
            if city.revision != revision:
                raise ValueError("City changed during download, retry")
            merge_feed(city, provider, stream)
            summary = rebuild(city, provider, streets)
            now = timezone.now()
            City.objects.filter(pk=code).update(
                lease=None,
                failures=0,
                last_success=now,
                next_check=next_night(
                    now, City.objects.values_list("timezone", flat=True).get(pk=code)
                ),
            )
            return summary
