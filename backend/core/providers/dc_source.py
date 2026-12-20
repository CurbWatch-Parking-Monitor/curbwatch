"""DC GIS data acquisition. No vehicle lookup or DMV requests."""

import calendar
import gzip
import hashlib
import json
import os
import tempfile
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timedelta
from functools import lru_cache
from pathlib import Path
from statistics import median
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

from ..import_errors import ImportValidationError

ZONE = ZoneInfo("America/New_York")
ROOT = "https://maps2.dcgis.dc.gov/dcgis/rest/services/"
FIRST_MONTH = date(2009, 1, 1)
PARKING = ROOT + "DCGIS_DATA/Violations_Parking_{}/MapServer"
MAR = ROOT + "DCGIS_DATA/Location_WebMercator/FeatureServer"
ROADS = ROOT + "DCGIS_APPS/DDOT_TOPS/MapServer/5"
FIELDS = (
    "TICKET_NUMBER,ISSUE_DATE,ISSUE_TIME,LOCATION,MAR_ID,VIOLATION_CODE,"
    "VIOLATION_PROC_DESC,FINE_AMOUNT,DISPOSITION_DESC"
)


def request(url, **params):
    query = urlencode({"f": "json", **params})
    req = Request(
        url + "?" + query,
        headers={"User-Agent": "CurbWatch public maps", "Accept-Encoding": "gzip"},
    )
    for attempt in range(4):
        try:
            with urlopen(req, timeout=60) as response:
                body = response.read()
                if response.headers.get("Content-Encoding") == "gzip":
                    body = gzip.decompress(body)
                result = json.loads(body)
            if "error" in result:
                raise ValueError(f"ArcGIS error: {result['error'].get('message')}")
            return result
        except (OSError, ValueError, EOFError):
            if attempt == 3:
                raise
            time.sleep(2**attempt)


def inventory(url, where):
    data = request(url + "/query", where=where, returnIdsOnly="true")
    ids = data.get("objectIds")
    if not isinstance(ids, list) or len(ids) != len(set(ids)) or data.get("exceededTransferLimit"):
        raise ImportValidationError("Invalid ArcGIS source IDs")
    return sorted(ids)


def membership(url, where="1=1"):
    ids = inventory(url, where)
    if not ids:
        raise ImportValidationError("Invalid ArcGIS source IDs")
    return ids


def records(url, fields, *, geometry=False, ids=None, where="1=1", oid="OBJECTID"):
    """Range pages fit GET limits. Compare every returned ID to the source inventory."""
    if ids is None:
        ids = membership(url, where)
    query = url + "/query"
    required = set(fields.split(","))

    def page(batch):
        data = request(
            query,
            where=f"({where}) AND {oid} >= {batch[0]} AND {oid} <= {batch[-1]}",
            returnGeometry=str(geometry).lower(),
            outSR=4326,
            outFields=oid + "," + fields,
            orderByFields=oid + " ASC",
            resultRecordCount=len(batch),
        )
        rows = data["features"]
        if [r["attributes"][oid] for r in rows] != batch:
            raise ImportValidationError("ArcGIS returned an incomplete or changed page")
        if any(not required.issubset(row["attributes"]) for row in rows):
            raise ImportValidationError("ArcGIS schema changed")
        return rows

    with ThreadPoolExecutor(max_workers=3) as pool:
        # Limit outstanding work even on the large address layer.
        # DC's older annual MapServers cap pages at 1,000 features.
        size = 1000 if "Violations_Parking_" in url else 2000
        for i in range(0, len(ids), 3 * size):
            batches = [ids[j : j + size] for j in range(i, min(len(ids), i + 3 * size), size)]
            for rows in pool.map(page, batches):
                yield from rows
    if membership(url, where) != ids:
        raise ImportValidationError("ArcGIS membership changed during download")


@lru_cache(maxsize=1024)
def local_day(ms):
    return datetime.fromtimestamp(ms / 1000, ZONE).date() if ms is not None else None


def previous(month):
    return (month - timedelta(days=1)).replace(day=1)


def catalog(year):
    base = PARKING.format(year)
    data = request(base)
    entries = data.get("tables", []) + data.get("layers", [])
    result = {}
    for n in range(1, 13):
        title = f"Parking Violations - {calendar.month_name[n]} {year}"
        matches = [item for item in entries if item["name"] == title]
        if len(matches) > 1:
            raise ValueError(f"Ambiguous DC layer for {title}")
        if matches:
            result[date(year, n, 1)] = f"{base}/{matches[0]['id']}"
    return result


def cache_directory():
    directory = Path(os.environ.get("DC_CACHE_DIR", Path.home() / ".cache" / "curbwatch-dc"))
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    return directory


def cache_path(url, fields, geometry=False):
    key = hashlib.sha256(f"{url}|{fields}|{geometry}".encode()).hexdigest()
    return cache_directory() / (key + ".gz")


def extract(url, fields, *, geometry=False, lifetime=timedelta(days=1), verify=False):
    """Atomically cache a complete layer. Hash the uncompressed records on every read."""
    path = cache_path(url, fields, geometry)
    if not path.exists() or time.time() - path.stat().st_mtime >= lifetime.total_seconds():
        ids = membership(url)
        if request(url + "/query", where="1=1", returnCountOnly="true")["count"] != len(ids):
            raise ImportValidationError("Inconsistent DC source count")

        def lines():
            for row in records(url, fields, geometry=geometry, ids=ids):
                yield (
                    json.dumps(row, sort_keys=True, allow_nan=False, separators=(",", ":")).encode()
                    + b"\n"
                )

        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
            temporary = Path(tmp.name)
        try:
            digest = hashlib.sha256()
            with gzip.open(temporary, "wb", compresslevel=2) as out:
                for line in lines():
                    digest.update(line)
                    out.write(line)
                out.write(digest.hexdigest().encode() + b"\n")
            if verify:
                second = hashlib.sha256()
                for line in lines():
                    second.update(line)
                if second.digest() != digest.digest():
                    raise ImportValidationError("DC ticket contents changed during download")
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)
    try:
        yield from read_cache(path)
    except (OSError, ValueError, EOFError):
        path.unlink(missing_ok=True)
        raise


def read_cache(path):
    digest = hashlib.sha256()
    with gzip.open(path, "rb") as source:
        for line in source:
            if not line.startswith(b"{"):
                if line.strip() != digest.hexdigest().encode() or source.read(1):
                    raise ImportValidationError("DC cache checksum failed")
                return
            digest.update(line)
            yield json.loads(line)
    raise ImportValidationError("Truncated DC cache")


def street_sources():
    return (
        extract(
            MAR + "/5",
            "MAR_ID,BLOCKKEY,ON_STREET_DISPLAY,ADDRESS_RANGE_LOW,ADDRESS_RANGE_HIGH,FROM_STREET_DISPLAY,TO_STREET_DISPLAY,ON_STREET_QUADRANT",
        ),
        extract(ROADS, "BLOCKKEY,STREETNAME,STREETTYPE,QUADRANT,ROADTYPE", geometry=True),
        extract(MAR + "/0", "MAR_ID,BLOCKKEY,QUADRANT"),
    )


def month_end(month):
    return month.replace(day=calendar.monthrange(month.year, month.month)[1])


def layer_count(url):
    return request(url + "/query", where="1=1", returnCountOnly="true")["count"]


def status_revision(url, count):
    """Trust a layer timestamp only if every ticket has one."""
    stats = [
        dict(statisticType=kind, onStatisticField="GIS_LAST_MOD_DTTM", outStatisticFieldName=alias)
        for kind, alias in (("count", "nmodified"), ("max", "lastmodified"))
    ]
    try:
        result = request(
            url + "/query", where="1=1", outStatistics=json.dumps(stats), returnGeometry="false"
        )
        (feature,) = result["features"]
        values = {k.lower(): v for k, v in feature["attributes"].items()}
    except (OSError, ValueError, KeyError, EOFError):
        # Older layers can lack GIS_LAST_MOD_DTTM. A missing optimization
        # must never block discovery or skip a verified ticket download.
        return None
    if values.get("nmodified") == count and type(values.get("lastmodified")) is int:
        return values["lastmodified"]
    return None


def months(today, first=None, *, defer_history=False):
    """Ignore pre-created future tables, never step over a gap inside the archive."""
    month = previous(today.replace(day=1))
    years = {}
    result = {}
    while True:
        if month.year not in years:
            years[month.year] = catalog(month.year)
        url = years[month.year].get(month)
        if url and defer_history and len(result) >= 13:
            # Check older counts just before their batch, so a slow monthly
            # table cannot block the whole collection from making progress.
            result[month] = (url, None)
        elif url:
            count = layer_count(url)
            # DC tables can contain a placeholder row before the monthly release.
            if count >= 10000 or (len(result) >= 13 and count > 1):
                result[month] = (url, count)
            elif result:
                raise ValueError(f"Incomplete DC archive month {month:%Y-%m}")
        elif result:
            raise ValueError(f"Missing DC archive month {month:%Y-%m}")
        if len(result) >= 13 and (not first or month <= first.replace(day=1)):
            # A partial upload can already have rows on every day. Fail closed
            # on an anomalous volume even if the server agrees with itself.
            # Compare only the current map's months. Historic issuance fell
            # sharply in 2020 and must not be judged against today's volume.
            counts = [n for _, n in result.values()][:13]
            if min(counts) < median(counts) / 2:
                raise ImportValidationError("Unusually low DC monthly volume, check the release")
            return result
        if not result and (today - month).days > 150:
            raise ImportValidationError("No recent DC parking release")
        month = previous(month)


def monthly_rows(month, layer, recent, *, fresh=False):
    url, count = layer
    days = Counter()
    lifetime = timedelta(hours=12) if recent else timedelta(days=30)
    for row in extract(url, FIELDS, lifetime=timedelta(0) if fresh else lifetime, verify=True):
        day = local_day(row["attributes"]["ISSUE_DATE"])
        if day is None or day.replace(day=1) != month:
            cache_path(url, FIELDS).unlink(missing_ok=True)
            raise ValueError(f"Unexpected issue date in {month:%Y-%m}")
        days[day] += 1
        yield row
    if sum(days.values()) != count or len(days) != month_end(month).day:
        cache_path(url, FIELDS).unlink(missing_ok=True)
        raise ValueError(f"Incomplete DC parking release {month:%Y-%m}")


def ticket_days(url, first, last):
    """ArcGIS evaluates the timestamp predicate in the layer's Eastern time zone."""
    after = last + timedelta(days=1)
    where = (
        f"ISSUE_DATE >= TIMESTAMP '{first} 00:00:00' AND ISSUE_DATE < TIMESTAMP '{after} 00:00:00'"
    )
    ids = membership(url, where)
    if request(url + "/query", where=where, returnCountOnly="true")["count"] != len(ids):
        raise ImportValidationError("Inconsistent DC source count")
    days = Counter()
    digest = hashlib.sha256()
    for row in records(url, FIELDS, ids=ids, where=where):
        day = local_day(row["attributes"]["ISSUE_DATE"])
        if day is None or not first <= day <= last:
            raise ImportValidationError("DC issue date outside requested range")
        days[day] += 1
        digest.update(json.dumps(row, sort_keys=True, allow_nan=False).encode())
        yield row
    if len(days) != (last - first).days + 1 or sum(days.values()) != len(ids):
        raise ImportValidationError("Incomplete DC parking date range")
    second = hashlib.sha256()
    for row in records(url, FIELDS, ids=ids, where=where):
        second.update(json.dumps(row, sort_keys=True, allow_nan=False).encode())
    if second.digest() != digest.digest():
        raise ImportValidationError("DC ticket contents changed during download")
