"""City-local issuance counts. Writers hold the same City lock as the archive."""

import json
from collections import Counter, defaultdict
from datetime import date, timedelta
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


def _street_columns(provider):
    """Internal SQL expressions for street, borough and public violation category."""
    if provider is new_york_city:
        return "feature->>7, feature->>3", "feature->>2"
    elif provider is montgomery:
        # Only resolved street addresses carry a street key. Never count a
        # garage or lot against its street address.
        return "feature->>'street', NULL", "feature #>> '{attributes,violation_code}'"
    elif provider is baltimore_archive:
        return "feature #>> '{attributes,Address}', NULL", "feature #>> '{attributes,ViolCode}'"
    elif provider is buffalo:
        return (
            "feature #>> '{attributes,violation_street}', NULL",
            "feature #>> '{attributes,viodesc}'",
        )
    elif provider is washington_dc:
        return (
            "feature #>> '{attributes,LOCATION}', NULL",
            "feature #>> '{attributes,VIOLATION_CODE}'",
        )
    return "feature #>> '{attributes,location}', NULL", "feature #>> '{attributes,description}'"


def daily_counts(code, provider, scope, args):
    """Stream just the required columns. Never join account vehicles or private tickets."""
    location, _ = _street_columns(provider)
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


# Product copy belongs in the client. Only stable category keys cross the API.
# NYC uses the precise DOF codes here. In particular, code 20 excludes street
# cleaning (21) and no standing (14), unlike the broader category on the risk map.
_NYC_KINDS = {"20": "no_parking", "46": "double_parking", "21": "sweeping", "40": "hydrant"}
_OTHER_KINDS = {
    "No parking zone": "restricted",
    "Odd/even side": "alternate",
    "Alternate parking": "alternate",
    "Street cleaning": "sweeping",
    "Meter & time limit": "meter",
    "Rush hour": "rush",
    "Fire hydrant": "hydrant",
    "Loading zone": "loading",
    "Expired meter": "meter",
    "Time limit": "meter",
    "No stopping or standing": "restricted",
    "Registration": "registration",
    "Registration & inspection": "registration",
}


def _fact_kind(provider, value):
    if provider is new_york_city:
        return _NYC_KINDS.get(value)
    if provider is syracuse:
        category = syracuse.CATEGORY_NAMES[syracuse.category(value)]
    elif provider is baltimore_archive:
        if not value or not value.isdecimal():
            return None
        index = provider.CATEGORY.get(int(value))
        if index is None:
            return None
        category = provider.CATEGORIES[index]
    elif provider is buffalo:
        category = buffalo.CATEGORIES[buffalo.category(value)]
    else:
        index = provider.BY_CODE.get(value)
        if index is None:
            return None
        category = tuple(provider.CATEGORIES)[index]
    return _OTHER_KINDS.get(category)


def street_facts(provider, catalog, groups):
    """Count a category citywide, then spotlight one unambiguous mapped street."""
    labels = {key: name for key, name, _ in catalog}
    totals = Counter()
    streets = defaultdict(Counter)
    for address, county, raw_kind, count in groups:
        kind = _fact_kind(provider, raw_kind)
        if not kind:
            continue
        totals[kind] += count
        street = labels.get(street_key(provider, address, county))
        if street:
            streets[kind][street] += count

    facts = []
    for kind in (
        "no_parking",
        "restricted",
        "double_parking",
        "sweeping",
        "alternate",
        "meter",
        "rush",
        "hydrant",
        "loading",
        "registration",
    ):
        counts = streets.get(kind)
        if counts:
            street = min(counts, key=lambda name: (-counts[name], name))
            facts.append(
                dict(kind=kind, tickets=totals[kind], street=street, street_tickets=counts[street])
            )
    # Prefer three distinct places, retaining the most common street for each
    # category even in a small city where one street leads several of them.
    seen = set()
    distinct, repeated = [], []
    for fact in facts:
        (repeated if fact["street"] in seen else distinct).append(fact)
        seen.add(fact["street"])
    return (distinct + repeated)[:3]


def _publish_facts(code, provider, catalog, end):
    # Run once on publication, never on a phone's request. Group only the
    # columns we need from the seven indexed dates of the municipal archive.
    location, category = _street_columns(provider)
    with connection.cursor() as cursor:
        cursor.execute(
            f"""
            SELECT {location}, {category}, count(*)
            FROM core_publicviolation
            WHERE city_id=%s AND in_feed AND issued_on BETWEEN %s AND %s
            GROUP BY 1, 2, 3
            """,
            [code, end - timedelta(days=6), end],
        )
        facts = street_facts(provider, catalog, cursor)
    City.objects.filter(pk=code).update(weekly_street_facts=facts)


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
    if end is not None:
        _publish_facts(code, provider, catalog, end)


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
            SELECT c.code, c.name, r.starts_on, r.ends_on, r.label, r.tickets, r.ties, r.high, r.low,
                   c.weekly_street_facts::text
            FROM core_city c
            LEFT JOIN ranked r ON r.city_id=c.code AND (r.high <= 3 OR r.low <= 3)
            WHERE c.coverage_end IS NOT NULL
            ORDER BY c.name, c.code, r.high
        """)
        cities = {}
        for code, name, start, end, street, count, ties, high, low, facts in cursor:
            if code not in cities:
                cities[code] = dict(
                    code=code,
                    name=name,
                    starts_on=start,
                    ends_on=end,
                    most=[],
                    fewest=[],
                    facts=json.loads(facts) if start else [],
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
