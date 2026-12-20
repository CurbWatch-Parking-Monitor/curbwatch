"""City-local issuance counts. Writers hold the same City lock as the archive."""

from collections import Counter
from datetime import date
from functools import lru_cache

from django.db import connection
from django.db.models import Sum

from .models import Block, City
from .providers import (
    baltimore_archive,
    buffalo,
    dc_source,
    montgomery,
    new_york_city,
    syracuse,
    washington_dc,
)


@lru_cache(maxsize=65536)
def street_key(provider, location, county=None):
    # Match a street without depending on a block number, clock or historical geometry.
    if not location:
        return None
    if provider is baltimore_archive:
        parsed = baltimore_archive.address(location)
        return parsed[0] if parsed else None
    if provider is montgomery:
        return location.upper()
    if provider is buffalo:
        return buffalo.street_key(location)
    if provider is new_york_city:
        borough = new_york_city.COUNTY.get((county or "").upper())
        if borough:
            return f"{new_york_city.street_name(location)} · {new_york_city.BOROUGHS[borough]}"
    elif provider is washington_dc:
        _, quad, match = washington_dc.street_address(location)
        if quad and match:
            return washington_dc.street_name(match[3])
    else:
        return syracuse.street_key(location)
    return None


def street_catalog(code, provider):
    """Only publish unambiguous labels from the current city map."""
    streets = Block.objects.filter(city_id=code).values("street").annotate(baseline=Sum("tickets"))
    catalog = {}
    for row in streets:
        label = row["street"]
        if provider is new_york_city:
            name, _, borough = label.rpartition(" · ")
            key = f"{new_york_city.street_name(name)} · {borough}"
        elif provider in (montgomery, baltimore_archive):
            key = label.upper()
        elif provider is buffalo:
            key = buffalo.street_key(label)
        elif provider is washington_dc:
            key = washington_dc.street_name(label)
        else:
            key = syracuse.street_key(label)
        if key:
            catalog[key] = None if key in catalog else (key, label, row["baseline"] > 0)
    return [entry for entry in catalog.values() if entry]


def daily_counts(code, provider, scope, args):
    """Stream just the required columns. Never join account vehicles or private tickets."""
    if provider is new_york_city:
        location = "feature->>7, feature->>3"
    elif provider is montgomery:
        # Only resolved street addresses carry a street key. Never count a
        # garage or lot against its street address.
        location = "feature->>'street', NULL"
    elif provider is baltimore_archive:
        location = "feature #>> '{attributes,Address}', NULL"
    elif provider is buffalo:
        location = "feature #>> '{attributes,violation_street}', NULL"
    elif provider is washington_dc:
        location = "feature #>> '{attributes,LOCATION}', NULL"
    else:
        location = "feature #>> '{attributes,location}', NULL"
    totals = Counter()
    with connection.chunked_cursor() as cursor:
        cursor.execute(
            f"""
            SELECT issued_on, badge_number, officer_id, {location}
            FROM core_publicviolation saved
            WHERE city_id=%s AND in_feed AND issued_on IS NOT NULL AND ({scope})
            """,
            [code, *args],
        )
        while rows := cursor.fetchmany(10000):
            for day, badge, officer, address, county in rows:
                totals[day, "total", ""] += 1
                if badge:
                    totals[day, "badge", badge] += 1
                elif officer:
                    totals[day, "officer", officer] += 1
                key = street_key(provider, address, county)
                if key and len(key) <= 256:
                    totals[day, "street", key] += 1
    return totals


def refresh_days(code, provider, scope, args):
    """Replace the authoritative dates, including dates that became empty.

    The only SQL fragments here are archive.scoped's internal date predicates.
    Adjust lifetime counts by the net change so replays are idempotent.
    """
    counts = daily_counts(code, provider, scope, args)
    with connection.cursor() as cursor:
        cursor.execute("""
            CREATE TEMP TABLE new_daily (
                issued_on date, kind text, label text, tickets integer
            ) ON COMMIT DROP
        """)
        with cursor.copy("COPY new_daily FROM STDIN") as copy:
            for identity, n in counts.items():
                copy.write_row((*identity, n))
        cursor.execute(
            f"""
            WITH removed AS (
                DELETE FROM core_ticket_daily saved WHERE city_id=%s AND ({scope})
                RETURNING kind, label, tickets
            ), changes AS (
                SELECT kind, label, sum(n) AS delta FROM (
                    SELECT kind, label, -tickets AS n FROM removed
                    UNION ALL SELECT kind, label, tickets FROM new_daily
                ) entries GROUP BY kind, label HAVING sum(n) <> 0
            )
            MERGE INTO core_ticket_totals t USING changes c
              ON t.city_id=%s AND t.kind=c.kind AND t.label=c.label
            WHEN MATCHED AND t.tickets + c.delta = 0 THEN DELETE
            WHEN MATCHED THEN UPDATE SET tickets=t.tickets + c.delta
            WHEN NOT MATCHED THEN INSERT (city_id,kind,label,tickets)
                VALUES (%s,c.kind,c.label,c.delta)
            """,
            [code, *args, code, code],
        )
        cursor.execute(
            "INSERT INTO core_ticket_daily SELECT %s, issued_on, kind, label, tickets FROM new_daily",
            [code],
        )
        cursor.execute("DROP TABLE new_daily")


def missing_months(city):
    """Use the existing archive inventory as a resumable backfill checkpoint."""
    stats = city.archive_state.get("stats", {})
    if not stats:
        return []
    with connection.cursor() as cursor:
        cursor.execute(
            """
            SELECT date_trunc('month',issued_on)::date, sum(tickets)
            FROM core_ticket_daily WHERE city_id=%s AND kind='total' GROUP BY 1
            """,
            [city.pk],
        )
        covered = {str(month): n for month, n in cursor}
    return sorted(
        date.fromisoformat(month)
        for month, values in stats.items()
        if month != "undated" and values[1] != covered.get(month, 0)
    )


def refresh_month(code, provider, month):
    refresh_days(
        code, provider, "saved.issued_on BETWEEN %s AND %s", [month, dc_source.month_end(month)]
    )


def publish_leaderboards(code, provider):
    """Swap the city's four rankings atomically, only after its import completes."""
    end = City.objects.values_list("coverage_end", flat=True).get(pk=code)
    catalog = street_catalog(code, provider)
    with connection.cursor() as cursor:
        cursor.execute("""
            CREATE TEMP TABLE ranking_streets (
                key text PRIMARY KEY, street text, observed boolean
            ) ON COMMIT DROP
        """)
        with cursor.copy("COPY ranking_streets FROM STDIN") as copy:
            for row in catalog:
                copy.write_row(row)
        cursor.execute("DELETE FROM core_ticket_leaderboard WHERE city_id=%s", [code])
        cursor.execute(
            """
            INSERT INTO core_ticket_leaderboard
                (city_id,board,period,starts_on,ends_on,kind,label,tickets,most_rank,fewest_rank)
            WITH windows(period, starts_on, ends_on) AS (
                VALUES ('day', %(end)s::date, %(end)s::date),
                       ('week', %(end)s::date-6, %(end)s::date),
                       ('month', %(end)s::date-29, %(end)s::date)
                UNION ALL
                SELECT 'all', min(issued_on), max(issued_on)
                FROM core_ticket_daily WHERE city_id=%(city)s AND kind='total'
            ), recent AS (
                SELECT kind, label, sum(tickets) FILTER (WHERE issued_on=%(end)s) AS day,
                       sum(tickets) FILTER (WHERE issued_on>=%(end)s::date-6) AS week,
                       sum(tickets) AS month
                FROM core_ticket_daily
                WHERE city_id=%(city)s AND issued_on BETWEEN %(end)s::date-29 AND %(end)s
                GROUP BY kind, label
            ), counts AS (
                SELECT p.period, kind, label, p.n FROM recent
                CROSS JOIN LATERAL (VALUES ('day',day),('week',week),('month',month)) p(period,n)
                WHERE p.n IS NOT NULL
                UNION ALL
                SELECT 'all', kind, label, tickets FROM core_ticket_totals WHERE city_id=%(city)s
            ), streets AS (
                SELECT c.period, s.street, c.n FROM counts c
                JOIN ranking_streets s ON s.key=c.label WHERE c.kind='street'
            ), eligible AS (
                SELECT 'issuers' AS board, period, kind, label, n FROM counts
                WHERE kind IN ('badge','officer')
                UNION ALL
                SELECT 'streets', p.period, 'street', s.street, coalesce(t.n,0)
                FROM (SELECT DISTINCT period FROM streets) p CROSS JOIN ranking_streets s
                LEFT JOIN streets t ON t.period=p.period AND t.street=s.street
                WHERE t.n IS NOT NULL OR (s.observed AND p.period<>'all')
            )
            SELECT %(city)s, board, period, starts_on, ends_on, kind, label, n,
                   rank() OVER (PARTITION BY board, period ORDER BY n DESC),
                   rank() OVER (PARTITION BY board, period ORDER BY n)
            FROM eligible JOIN windows USING (period)
            """,
            {"city": code, "end": end},
        )
        cursor.execute("DROP TABLE ranking_streets")


def weekly_streets():
    """One consistent read of the published boards, including cities awaiting data."""
    with connection.cursor() as cursor:
        cursor.execute("""
            WITH ranked AS (
                SELECT city_id, starts_on, ends_on, label, tickets,
                       count(*) OVER (PARTITION BY city_id, tickets) AS ties,
                       row_number() OVER (PARTITION BY city_id ORDER BY most_rank, label) AS high,
                       row_number() OVER (PARTITION BY city_id ORDER BY fewest_rank, label) AS low
                FROM core_ticket_leaderboard
                WHERE board='streets' AND period='week' AND kind='street'
            )
            SELECT c.code, c.name, r.starts_on, r.ends_on, r.label, r.tickets, r.ties, r.high, r.low
            FROM core_city c
            LEFT JOIN ranked r ON r.city_id=c.code AND (r.high <= 3 OR r.low <= 3)
            WHERE c.coverage_end IS NOT NULL
            ORDER BY c.name, c.code, r.high
        """)
        cities = {}
        for code, name, start, end, street, count, ties, high, low in cursor:
            if code not in cities:
                cities[code] = dict(
                    code=code, name=name, starts_on=start, ends_on=end, most=[], fewest=[]
                )
            if street is None:
                continue
            entry = dict(street=street, tickets=count, tied_streets=ties)
            if high <= 3:
                cities[code]["most"].append(entry)
            if low <= 3:
                cities[code]["fewest"].append((low, entry))
    for city in cities.values():
        city["fewest"] = [entry for _, entry in sorted(city["fewest"])]
    return list(cities.values())
