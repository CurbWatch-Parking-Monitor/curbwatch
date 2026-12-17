"""NYC Open Data reader for the municipal archive and public map exports."""

import csv
import gzip
import hashlib
import json
import os
import shutil
import tempfile
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import date, timedelta
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from ..import_errors import ImportValidationError

ROOT = "https://data.cityofnewyork.us/"
STREETS = "inkn-q76z"
# Official DOF Parking Violations Issued collection. The first file starts
# July 2013, but older postings also appear in subsequent fiscal files.
FISCAL = {
    2014: "jt7v-77mi",
    2015: "c284-tqph",
    2016: "kiv2-tbus",
    2017: "2bnn-yakx",
    2018: "a5td-mswe",
    2019: "faiq-9dfq",
    2020: "p7t3-5i9s",
    2021: "kvfd-bves",
    2022: "7mxj-7a6y",
    2023: "869v-vr48",
    2024: "8zf9-spf8",
    2025: "m5vz-tzqv",
    2026: "9mwx-gamw",
    2027: "pvqr-7yc4",
}
FIRST_MONTH = date(min(FISCAL) - 1, 7, 1)
DAILY_VOLUME_CHECK = 5_000
ROAD_COLUMNS = "physicalid,boroughcode,b5sc,full_street_name,l_low_hn,l_high_hn,r_low_hn,r_high_hn,rw_type,status,the_geom"
MAP_COLUMNS = "summons_number,issue_date,violation_code,violation_county,street_code1,street_code2,street_code3,street_name,house_number,violation_time"
ISSUE_COLUMNS = MAP_COLUMNS + ",issuer_code"
ISSUE_WIDTH = len(ISSUE_COLUMNS.split(","))


def request(path, params=None):
    url = ROOT + path
    if params:
        url += "?" + urlencode(params)
    headers = {"Accept-Encoding": "gzip", "User-Agent": "CurbWatch NYC"}
    if token := os.getenv("NYC_APP_TOKEN"):
        headers["X-App-Token"] = token
    timeout = 45 if params and "plate" in params else 150
    if params and params.get("$group") == "issue_date" and "$where" not in params:
        # A fiscal inventory now has a dedicated worker batch.
        timeout = 300
    return urlopen(Request(url, headers=headers), timeout=timeout)


def view(dataset):
    with request(f"api/views/{dataset}.json") as response:
        body = response.read()
        if response.headers.get("Content-Encoding") == "gzip":
            body = gzip.decompress(body)
        return json.loads(body)


def metadata(dataset):
    return view(dataset)["rowsUpdatedAt"]


def published_size(dataset):
    # Socrata's column count includes nulls. Use the independent total only
    # when the public view agrees across columns and with the grouped rows.
    sizes = {
        int(c["cachedContents"]["count"])
        for c in view(dataset).get("columns", [])
        if (c.get("cachedContents") or {}).get("count") is not None
    }
    return sizes.pop() if len(sizes) == 1 else None


def rows(path):
    with gzip.open(path, "rt", encoding="utf-8-sig", newline="") as stream:
        reader = csv.reader(stream)
        next(reader)
        yield from reader


def extract(dataset, columns, where, revision):
    cache = Path(os.environ.get("NYC_CACHE_DIR", Path.home() / ".cache" / "curbwatch-nyc"))
    cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    key = hashlib.sha256(f"{dataset}|{columns}|{where}|{revision}".encode()).hexdigest()
    path = cache / (key + ".csv.gz")
    if path.exists():
        return path
    params = {"$select": columns, "$limit": 20000000}
    if where:
        params["$where"] = where
    for attempt in range(3):
        temp = None
        try:
            with tempfile.NamedTemporaryFile(dir=cache, delete=False) as out:
                temp = Path(out.name)
                with request(f"resource/{dataset}.csv", params) as response:
                    if response.headers.get("Content-Encoding") == "gzip":
                        shutil.copyfileobj(response, out, 1024 * 256)
                    else:
                        with gzip.GzipFile(fileobj=out, mode="wb", compresslevel=2) as zipped:
                            shutil.copyfileobj(response, zipped, 1024 * 256)
            with gzip.open(temp, "rt", encoding="utf-8-sig") as stream:
                if next(csv.reader(stream)) != columns.split(","):
                    raise ImportValidationError("Unexpected NYC source schema")
                while stream.read(1024 * 256):
                    pass
            temp.replace(path)
            return path
        except (EOFError, OSError):
            if attempt == 2:
                raise
            time.sleep(3**attempt)
        finally:
            if temp:
                temp.unlink(missing_ok=True)


def period(start, end):
    return f"issue_date >= '{start}' AND issue_date < '{end + timedelta(days=1)}'"


def download(start, end, versions):
    with ThreadPoolExecutor(max_workers=3) as pool:
        requests = [pool.submit(extract, STREETS, ROAD_COLUMNS, None, versions[STREETS])]
        for dataset in versions:
            if dataset != STREETS:
                requests.append(
                    pool.submit(
                        extract, dataset, MAP_COLUMNS, period(start, end), versions[dataset]
                    )
                )
        return [r.result() for r in requests]


def fiscal_file(year):
    if year in FISCAL:
        return FISCAL[year]
    title = f"Parking Violations Issued - Fiscal Year {year}"
    query = urlencode({"domains": "data.cityofnewyork.us", "only": "datasets", "q": title})
    with urlopen("https://api.us.socrata.com/api/catalog/v1?" + query, timeout=30) as response:
        data = json.load(response)
    matches = [
        entry["resource"]["id"]
        for entry in data["results"]
        if entry["resource"]["name"] == title
        and entry["resource"].get("attribution") == "Department of Finance (DOF)"
    ]
    if len(matches) != 1:
        raise ValueError(f"Cannot verify NYC fiscal year {year}")
    return matches[0]


def query(dataset, **params):
    with request(f"resource/{dataset}.json", params) as response:
        body = response.read()
        if response.headers.get("Content-Encoding") == "gzip":
            body = gzip.decompress(body)
        return json.loads(body)


def count(dataset, where=None):
    params = {"$select": "count(*) as n"}
    if where:
        params["$where"] = where
    return int(query(dataset, **params)[0]["n"])


def versions(datasets):
    with ThreadPoolExecutor(max_workers=3) as pool:
        return dict(zip(datasets, pool.map(metadata, datasets), strict=True))


def closed_month(today, daily):
    # Future-dated errors and partial uploads occur even on an active release.
    end = today.replace(day=1) - timedelta(days=1)
    for _ in range(4):
        start = end.replace(day=1)
        if all(
            daily.get((start + timedelta(days=i)).isoformat(), 0) >= DAILY_VOLUME_CHECK
            for i in range(end.day)
        ):
            return end
        end = start - timedelta(days=1)
    raise ImportValidationError("No recent complete NYC month")


def release(today, previous=None):
    year = today.year + int(today.month >= 7)
    fiscal = [fiscal_file(year - 1), fiscal_file(year)]
    revisions = versions(fiscal)
    if previous and all(v <= previous.timestamp() for v in revisions.values()):
        return None
    daily = Counter()
    for dataset in fiscal:
        for row in query(
            dataset,
            **{
                "$where": period(today - timedelta(days=160), today),
                "$select": "issue_date,count(*) as n",
                "$group": "issue_date",
            },
        ):
            daily[row["issue_date"][:10]] += int(row["n"])
    end = closed_month(today, daily)
    start = end - timedelta(days=363)
    if start < date(year - 2, 7, 1):
        previous_file = fiscal_file(year - 2)
        revisions[previous_file] = metadata(previous_file)
    return start, end, {STREETS: metadata(STREETS), **revisions}


def prune_cache():
    # Reuse verified exports on retries, but limit retention of old releases.
    cache = Path(os.environ.get("NYC_CACHE_DIR", Path.home() / ".cache" / "curbwatch-nyc"))
    for cached in cache.glob("[0-9a-f]" * 64 + ".csv.gz"):
        if cached.stat().st_mtime < time.time() - 7 * 86400:
            cached.unlink(missing_ok=True)


def verified_files(start, end, revisions):
    prune_cache()
    paths = download(start, end, revisions)
    scope = period(start, end)
    with ThreadPoolExecutor(max_workers=3) as pool:
        counts = list(pool.map(lambda d: count(d, None if d == STREETS else scope), revisions))
    if versions(list(revisions)) != revisions:
        raise ImportValidationError("NYC data changed while downloading")
    return paths, counts


def verified_rows(path, expected):
    seen = 0
    try:
        for row in rows(path):
            seen += 1
            yield row
        if seen != expected:
            raise ImportValidationError("Truncated NYC export")
    except (OSError, EOFError, ValueError, csv.Error):
        path.unlink(missing_ok=True)
        raise


def inventory(dataset, start, end):
    """Count the full publication, even undated rows and earlier postings."""
    # Socrata can time out scanning an entire fiscal file with an OR NULL
    # predicate. Verify the unfiltered grouping before excluding future dates.
    scope = None if start == FIRST_MONTH else period(start, end)
    params = {
        "$select": "issue_date,count(*) as n",
        "$group": "issue_date",
        "$order": "issue_date",
        "$limit": 100000,
    }
    if scope:
        params["$where"] = scope
    results = query(dataset, **params)
    total = sum(int(row["n"]) for row in results)
    if (scope or total != published_size(dataset)) and total != count(dataset, scope):
        raise ImportValidationError("Incomplete NYC ticket inventory")
    days = Counter()
    for row in results:
        key = (row.get("issue_date") or "")[:10]
        if scope and not str(start) <= key <= str(end):
            raise ImportValidationError("NYC inventory outside requested period")
        if not key or date.fromisoformat(key) <= end:
            days[key] += int(row["n"])
    return dict(days)


def validate_issue_days(start, end, inventories, progress=None):
    # Unlike the latest partial uploads checked by closed_month, a verified
    # historical file can have quiet days. Recount those dates at the source.
    day = start
    while day <= end:
        key = day.isoformat()
        total = sum(days.get(key, 0) for days in inventories.values())
        if total <= 0:
            raise ImportValidationError(f"Missing NYC issue day {day} (0 rows)")
        if total < DAILY_VOLUME_CHECK:
            if progress:
                progress(f"Verifying NYC {day} ({total} rows)")
            # A stray posting in another year's file cannot fill a missing day.
            fiscal = day.year + int(day.month >= 7)
            primary = fiscal_file(fiscal)
            if not inventories.get(primary, {}).get(key):
                raise ImportValidationError(f"Missing NYC {day} in FY{fiscal} ({total} elsewhere)")
            for dataset, days in inventories.items():
                if expected := days.get(key):
                    actual = count(dataset, period(day, day))
                    if actual != expected:
                        raise ImportValidationError(
                            f"NYC {day} count mismatch (inventory {expected}, source {actual})"
                        )
        day += timedelta(days=1)


def read_issues(dataset, version, start, end, counts):
    # The first, exceptional batch collects pre-collection and undated
    # postings. It must never retire a record from a normal monthly range.
    early = start == date.min
    lo, hi = ("" if early else str(start)), str(end)
    expected = {k: v for k, v in counts.items() if lo <= k <= hi}
    if not expected:
        return
    scope = (
        f"issue_date < '{end + timedelta(days=1)}' OR issue_date IS NULL"
        if early
        else period(start, end)
    )
    path = extract(dataset, ISSUE_COLUMNS, scope, version)
    observed = Counter()
    for row in verified_rows(path, sum(expected.values())):
        if len(row) != ISSUE_WIDTH:
            raise ImportValidationError("Unexpected NYC issue columns")
        observed[row[1][:10]] += 1
        yield row
    if observed != expected:
        path.unlink(missing_ok=True)
        raise ImportValidationError("NYC export does not match daily inventory")
