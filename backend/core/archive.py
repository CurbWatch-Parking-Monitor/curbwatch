"""Reconcile full municipal feeds, then publish a rolling window from PostgreSQL."""

import json
from datetime import timedelta
from tempfile import TemporaryFile

from django.db import connection, transaction
from django.db.models import Max, Min
from django.utils import timezone
from psycopg.types.json import Jsonb

from .models import City, PublicViolation
from .providers import IMPORTERS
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
        cursor.execute(
            """
            INSERT INTO core_publicviolation AS saved
                (city_id,ticket_number,issued_on,status,feature,in_feed,first_seen,updated_at)
            SELECT %s,number,issued_on,status,feature,true,now(),now() FROM incoming
            ON CONFLICT (city_id,ticket_number) DO UPDATE
            SET issued_on=excluded.issued_on,status=excluded.status,feature=excluded.feature,
                in_feed=true,updated_at=now()
            WHERE NOT saved.in_feed OR saved.feature IS DISTINCT FROM excluded.feature
        """,
            [city.pk],
        )
        # Retain removed source rows for audit without publishing withdrawn data.
        cursor.execute(
            """
            UPDATE core_publicviolation AS saved SET in_feed=false,updated_at=now()
            WHERE city_id=%s AND in_feed AND NOT EXISTS
                (SELECT 1 FROM incoming WHERE number=saved.ticket_number)
        """,
            [city.pk],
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
                lease=None, failures=0, last_success=now, next_check=now + timedelta(days=1)
            )
            return summary
