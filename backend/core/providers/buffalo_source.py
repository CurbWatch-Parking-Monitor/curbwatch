"""Read only public issuance and street data from OpenData Buffalo."""

import csv
import gzip
import io
import json
from collections import Counter
from datetime import date, datetime, timedelta
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

from ..import_errors import ImportValidationError

FIRST = date(2007, 1, 1)
ZONE = ZoneInfo("America/New_York")
DAY = timedelta(days=1)
ROOT = "https://data.buffalony.gov/"
ROADS = "dbwm-jgtt"
SUMMONSES = "yvvn-sykd"
STREET_FIELDS = (
    "nysstreetid,status,completestreetname,label,posttype,the_geom,"
    "leftcitytownname,leftfromaddress,lefttoaddress,leftparity,"
    "rightcitytownname,rightfromaddress,righttoaddress,rightparity"
)
FIELDS = (
    "summno,summdt,viotime,viodesc,violation_address_number,violation_street,"
    "longitude,latitude,council_district"
)


def request(path, **params):
    url = ROOT + path + ("?" + urlencode(params) if params else "")
    headers = {"Accept-Encoding": "gzip", "User-Agent": "CurbWatch Buffalo"}
    return urlopen(Request(url, headers=headers), timeout=120)


def read(response):
    return (
        gzip.GzipFile(fileobj=response)
        if response.headers.get("Content-Encoding") == "gzip"
        else response
    )


def query(dataset, **params):
    with request(f"resource/{dataset}.json", **params) as response:
        return json.load(read(response))


def revisions():
    result = {}
    for dataset in (ROADS, SUMMONSES):
        with request(f"api/views/{dataset}.json") as response:
            version = json.load(read(response))["rowsUpdatedAt"]
        if type(version) is not int or version < 1:
            raise ImportValidationError("Missing Buffalo release version")
        result[dataset] = version
    return result


def period(first, end):
    return f"summdt >= '{first}' AND summdt < '{end + DAY}'"


def road_count():
    return int(query(ROADS, **{"$select": "count(*) as n"})[0]["n"])


def roads():
    count = road_count()
    rows = query(ROADS, **{"$select": STREET_FIELDS, "$limit": count})
    if not count or len(rows) != count or road_count() != count:
        raise ImportValidationError("Incomplete Buffalo roads export")
    return rows


def issue_date(value):
    issued = datetime.fromisoformat(value)
    if issued.tzinfo or issued.time() != datetime.min.time():
        raise ImportValidationError("Unexpected Buffalo summons date")
    return issued.date()


def inventory(first, end):
    rows = query(
        SUMMONSES,
        **{
            "$select": "summdt,count(*) as n,count(latitude) as lat,count(longitude) as lon",
            "$where": period(first, end),
            "$group": "summdt",
            "$limit": 50000,
        },
    )
    days = {issue_date(r["summdt"]): (int(r["n"]), int(r["lat"]), int(r["lon"])) for r in rows}
    if len(days) != len(rows) or any(not first <= day <= end for day in days):
        raise ImportValidationError("Invalid Buffalo daily inventory")
    return days


def coverage(end, days):
    # Take consecutive whole weeks only. A missing day is a broken export.
    # A day with summonses but no coordinates ends usable map history.
    for offset in range(364):
        day = end - offset * DAY
        if day not in days or days[day][0] <= 0:
            raise ImportValidationError("Missing Buffalo issuance day")
    usable = next((i for i in range(364) if not min(days[end - i * DAY][1:])), 364)
    weeks = usable // 7
    if weeks < 4:
        raise ImportValidationError("Insufficient continuous Buffalo map coverage")
    return end - (weeks * 7 - 1) * DAY


def tickets(first, end, days, versions):
    expected = {d: n for d, (n, _, _) in days.items() if first <= d <= end}
    params = {"$select": FIELDS, "$where": period(first, end), "$limit": sum(expected.values())}
    seen = set()
    counts = Counter()
    with request(f"resource/{SUMMONSES}.csv", **params) as response:
        rows = csv.DictReader(io.TextIOWrapper(read(response), encoding="utf-8-sig", newline=""))
        if rows.fieldnames != FIELDS.split(","):
            raise ImportValidationError("Unexpected Buffalo summons columns")
        for row in rows:
            if None in row or None in row.values():
                raise ImportValidationError("Incomplete Buffalo summons")
            number = row["summno"].strip()
            if not number or number in seen:
                raise ImportValidationError("Missing or duplicate Buffalo summons number")
            seen.add(number)
            day = issue_date(row["summdt"])
            if day not in expected:
                raise ImportValidationError("Buffalo summons outside requested range")
            counts[day] += 1
            yield {"attributes": row}
    if counts != expected or inventory(first, end) != {d: days[d] for d in expected}:
        raise ImportValidationError("Incomplete Buffalo summons export")
    if revisions() != versions:
        raise ImportValidationError("Buffalo source changed during download")
