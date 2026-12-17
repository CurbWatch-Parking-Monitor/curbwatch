"""Public Montgomery County DOT releases. Never request vehicle fields or remarks."""

import gzip
import json
from collections import Counter
from datetime import date, datetime, timedelta
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

from ..import_errors import ImportValidationError

ROOT = "https://data.montgomerycountymd.gov/"
ZONE = ZoneInfo("America/New_York")
TICKETS = "uyb2-cfmc"
ROADS = "9fzp-duv8"
DISTRICTS = "wqcs-ewvy"
PAGE = 25000
FIELDS = (
    "ticket_number,date_time,parking_division,ticket_location,violation_code,"
    "violation_description,issuing_agency"
)
ZIP_CODES = "('20814','20815','20816','20817')"


def read(path, **params):
    url = ROOT + path + ("?" + urlencode(params) if params else "")
    headers = {"Accept-Encoding": "gzip", "User-Agent": "CurbWatch Montgomery County"}
    with urlopen(Request(url, headers=headers), timeout=120) as response:
        if response.headers.get("Content-Encoding") == "gzip":
            with gzip.GzipFile(fileobj=response) as source:
                return json.load(source)
        return json.load(response)


def query(dataset, **params):
    rows = read(f"resource/{dataset}.json", **{"$" + k: v for k, v in params.items()})
    if not isinstance(rows, list):
        raise ImportValidationError("Invalid Montgomery County response")
    return rows


def revisions():
    versions = {}
    for dataset in (TICKETS, ROADS, DISTRICTS):
        version = read(f"api/views/{dataset}.json")["rowsUpdatedAt"]
        if type(version) is not int or version < 1:
            raise ImportValidationError("Invalid Montgomery County release")
        versions[dataset] = version
    return versions


def roads():
    where = f"l_zip in {ZIP_CODES} or r_zip in {ZIP_CODES}"
    count = int(query(ROADS, select="count(*) as n", where=where)[0]["n"])
    rows = query(
        ROADS,
        select="objectid,the_geom,istreet,l_f_add,l_t_add,r_f_add,r_t_add",
        where=where,
        order="objectid",
        limit=count,
    )
    if not count or len(rows) != count or len({r["objectid"] for r in rows}) != count:
        raise ImportValidationError("Incomplete Montgomery County street export")
    (district,) = query(DISTRICTS, select="the_geom", where="name='BETHESDA'")
    return rows, district["the_geom"]


def issue_date(value):
    # This floating time column loses AM/PM. Only the local date is trustworthy.
    stamp = datetime.fromisoformat(value)
    if stamp.tzinfo is not None:
        raise ImportValidationError("Unexpected Montgomery County time zone")
    return stamp.date()


def inventory():
    group = "date_trunc_ymd(date_time)"
    rows = query(TICKETS, select=f"{group} as day,count(*) as n", group=group, limit=50000)
    days = {issue_date(r["day"]): int(r["n"]) for r in rows}
    if not days or len(days) != len(rows) or min(days.values()) < 1:
        raise ImportValidationError("Invalid Montgomery County daily inventory")
    return days


def coverage(days):
    # The county replaces the file each fiscal year. Do not treat Sundays or
    # county holidays as missing downloads. Reject partial or mixed releases.
    if not days:
        raise ImportValidationError("Missing Montgomery County fiscal year")
    year = min(days).year
    start, end = date(year, 7, 1), date(year + 1, 6, 30)
    months = Counter((d.year, d.month) for d in days)
    if (
        not start <= min(days) < start + timedelta(days=7)
        or not end - timedelta(days=7) < max(days) <= end
        or end >= datetime.now(ZONE).date()
        or len(months) != 12
        or min(months.values()) < 15
    ):
        raise ImportValidationError("Incomplete Montgomery County fiscal year")
    return start, end


def tickets(days, versions):
    expected = sum(days.values())
    first, after = min(days), max(days) + timedelta(days=1)
    where = f"date_time >= '{first}' AND date_time < '{after}'"
    seen = set()
    counts = Counter()
    for offset in range(0, expected, PAGE):
        size = min(PAGE, expected - offset)
        page = query(
            TICKETS, select=FIELDS, where=where, order="ticket_number", limit=size, offset=offset
        )
        if len(page) != size:
            raise ImportValidationError("Truncated Montgomery County ticket page")
        for row in page:
            number = row["ticket_number"].strip()
            day = issue_date(row["date_time"])
            if not number or number in seen or day not in days:
                raise ImportValidationError(
                    "Missing, duplicate or out-of-range Montgomery County ticket"
                )
            seen.add(number)
            counts[day] += 1
            yield row
    current = {day: n for day, n in inventory().items() if first <= day < after}
    if counts != days or current != days or revisions() != versions:
        raise ImportValidationError("Incomplete or changing Montgomery County export")
