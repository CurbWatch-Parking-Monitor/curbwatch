"""Syracuse open data adapter derived from ios/Tools/build_risk_snapshot.py."""

import json
import re
import time
import urllib.parse
import urllib.request
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, date, datetime, timedelta
from itertools import batched

from .rollups import Activity

TICKETS = (
    "https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/"
    "Parking_Violations_2023_Present/FeatureServer/0"
)
HISTORICAL = TICKETS.replace("2023_Present", "2007_2022")
HISTORICAL_YEARS = range(2007, 2023)
CURRENT_START = date(2023, 1, 1)
STREETS = (
    "https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/"
    "Syracuse_Ratings_Open_Data_Copy_2023/FeatureServer/0"
)
WEEKS = 52
HEADERS = {"User-Agent": "CurbWatch snapshot builder"}

CATEGORIES = [
    ("Meter & time limit", ("OVERTIME", "METER")),
    ("Odd/even side", ("ODD/EVEN",)),
    ("Registration & inspection", ("UNINSPECTED", "UNREGSTRD", "LICENSE PLATE", "REGIST")),
    ("No parking zone", ("NO STOPPING", "NO STPNG", "NO PARKING", "NO STANDING")),
    ("Loading zone", ("LOADING",)),
    ("Fire hydrant", ("HYDRANT",)),
    ("Accessible spot", ("HANDICAP",)),
    ("Permit only", ("PERMIT", "LIMITED PARKING")),
    ("Blocking traffic", ("OBSTRUCT", "CROSSWALK", "SIDEWALK", "DRIVEWAY", "DOUBLE")),
    ("Snow emergency", ("SNOW", "EMERGENCY")),
]
OTHER = len(CATEGORIES)
CATEGORY_NAMES = [name for name, _ in CATEGORIES] + ["Other"]

ALIASES = {
    "STREET": "ST",
    "AVENUE": "AVE",
    "AV": "AVE",
    "BOULEVARD": "BLVD",
    "ROAD": "RD",
    "DRIVE": "DR",
    "LANE": "LN",
    "COURT": "CT",
    "PLACE": "PL",
    "TERRACE": "TER",
    "PARKWAY": "PKWY",
    "NORTH": "N",
    "SOUTH": "S",
    "EAST": "E",
    "WEST": "W",
}
DIRECTIONS = {"N", "S", "E", "W"}


def request(url, **params):
    params.setdefault("f", "json")
    body = urllib.parse.urlencode(params).encode()
    for attempt in range(5):
        try:
            req = urllib.request.Request(url, data=body, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=90) as response:
                data = json.load(response)
            if isinstance(data, dict) and data.get("error"):
                raise RuntimeError(data["error"])
            return data
        except Exception:
            if attempt == 4:
                raise
            time.sleep(2 * (attempt + 1))
    raise AssertionError("unreachable")


def street_key(value):
    """Canonical street key: backend normalization, with N/S/E/W moved to the end."""
    value = re.sub(r"\b(?:\d+[-–]?\d*|BLOCK|BLK|OF|REAR)\b", " ", str(value).upper())
    words = [ALIASES.get(w, w) for w in re.sub("[^A-Z0-9 ]", " ", value).split()]
    direction = ""
    if len(words) > 2 and words[0] in DIRECTIONS:
        direction = words.pop(0)
    elif len(words) > 2 and words[-1] in DIRECTIONS:
        direction = words.pop()
    base = " ".join(words)
    return f"{base}|{direction}" if direction else base


def pretty(value):
    """'Water St E' -> 'E Water St', 'ACKERMAN AVE.' -> 'Ackerman Ave'."""
    words = re.sub(r"[.,;]", " ", str(value or "")).split()
    words = [w.capitalize() if w.isupper() and len(w) > 2 else w for w in words]
    if len(words) > 2 and words[-1].upper() in DIRECTIONS:
        words.insert(0, words.pop().upper())
    return " ".join(words)


def category(description):
    text = (description or "").upper()
    for index, (_, needles) in enumerate(CATEGORIES):
        if any(needle in text for needle in needles):
            return index
    return OTHER


def fetch_streets():
    expected = request(STREETS + "/query", where="1=1", returnCountOnly="true")["count"]
    features = []
    for offset in range(0, expected, 1000):
        page = request(
            STREETS + "/query",
            where="1=1",
            outFields="FID,STREET_NAM,FROM_STREE,TO_STREET,BLOCK",
            outSR="4326",
            orderByFields="FID ASC",
            resultOffset=offset,
            resultRecordCount=1000,
            f="geojson",
        )
        features.extend(page["features"])
    if len(features) != expected:
        raise RuntimeError(f"Street download incomplete: {len(features)} of {expected}")
    return features


def revision(layer=TICKETS):
    return request(layer)["editingInfo"]["dataLastEditDate"]


def timestamp(day):
    return f"TIMESTAMP '{day.isoformat()} 00:00:00'"


def older_counts(before):
    """Detect backfilled months without requesting any historical ticket attributes."""
    where = f"issued_date < {timestamp(before)}"
    data = request(
        TICKETS + "/query",
        where=where,
        returnGeometry="false",
        groupByFieldsForStatistics="EXTRACT(YEAR FROM issued_date)*100 + EXTRACT(MONTH FROM issued_date)",
        outStatistics=json.dumps(
            [
                {
                    "statisticType": "count",
                    "onStatisticField": "ObjectId",
                    "outStatisticFieldName": "tickets",
                }
            ]
        ),
    )
    totals = {}
    for feature in data["features"]:
        row = feature["attributes"]
        year, month = divmod(int(row["EXPR_1"]), 100)
        totals[date(year, month, 1)] = int(row["tickets"])
    if (
        data.get("exceededTransferLimit")
        or sum(totals.values())
        != request(TICKETS + "/query", where=where, returnCountOnly="true")["count"]
    ):
        raise ValueError("Incomplete Syracuse monthly counts")
    return totals


def fetch_tickets(since=None, expected_revision=None, *, corrections=()):
    """The ArcGIS date field stores local wall time labelled as UTC."""
    version = expected_revision if expected_revision is not None else revision()
    where = "1=1" if since is None else f"issued_date >= {timestamp(since)} OR issued_date IS NULL"
    for first, last in corrections:
        where += f" OR (issued_date >= {timestamp(first)} AND issued_date < {timestamp(last + timedelta(days=1))})"
    yield from fetch_layer(TICKETS, "ObjectId", version, where)


def fetch_year(year, version):
    first, stop = date(year, 1, 1), date(year + 1, 1, 1)
    where = f"issued_date >= {timestamp(first)} AND issued_date < {timestamp(stop)}"
    yield from fetch_layer(HISTORICAL, "ObjectID", version, where)


def fetch_layer(layer, oid, version, where):
    query = layer + "/query"
    count = request(query, where=where, returnCountOnly="true")["count"]
    ids = sorted(request(query, where=where, returnIdsOnly="true")["objectIds"])
    if not count or len(ids) != count or len(set(ids)) != count:
        raise RuntimeError("Incomplete ticket ID list")

    def page(batch):
        data = request(
            query,
            objectIds=",".join(map(str, batch)),
            outFields="*",
            outSR="4326",
            returnGeometry="true",
        )
        rows = data["features"]
        if sorted(item["attributes"][oid] for item in rows) != list(batch):
            raise RuntimeError("Ticket download incomplete or duplicated")
        return rows

    with ThreadPoolExecutor(max_workers=2) as workers:
        for rows in workers.map(page, batched(ids, 1000, strict=False)):
            yield from rows
    if revision(layer) != version:
        raise RuntimeError("Source changed during download")


def issued_at(attributes):
    # The Syracuse export labels local wall time as UTC.
    value = attributes["issued_date"]
    return (
        datetime.fromtimestamp(value / 1000, UTC).replace(tzinfo=None)
        if value is not None
        else None
    )


def identify(feature):
    attributes = feature["attributes"]
    local = issued_at(attributes)
    return attributes["ticket_number"], local.date() if local else None, attributes["status"]


def index(raw_streets):

    # Group segments into blocks: street key -> block number -> geometry and cross streets.
    names = defaultdict(Counter)
    blocks = defaultdict(dict)
    for feature in raw_streets:
        p, geometry = feature["properties"], feature.get("geometry")
        if not geometry or not p.get("STREET_NAM"):
            continue
        key = street_key(p["STREET_NAM"])
        names[key][pretty(p["STREET_NAM"])] += 1
        try:
            number = int(float(str(p.get("BLOCK") or "0").strip() or 0)) // 100 * 100
        except ValueError:
            number = 0
        lines = (
            [geometry["coordinates"]]
            if geometry["type"] == "LineString"
            else geometry["coordinates"]
            if geometry["type"] == "MultiLineString"
            else []
        )
        entry = blocks[key].setdefault(
            number,
            {"from": pretty(p.get("FROM_STREE")), "to": pretty(p.get("TO_STREET")), "lines": []},
        )
        for line in lines:
            entry["lines"].append([round(c, 5) for point in line for c in point[:2]])

    # Streets that only differ by direction let an undirected ticket address still resolve.
    by_base = defaultdict(list)
    for key in blocks:
        by_base[key.split("|")[0]].append(key)

    return blocks, names, resolver(blocks, by_base)


def resolver(blocks, by_base):
    def resolve(location):
        key = street_key(location)
        if key in blocks:
            return key
        base = key.split("|")[0]
        return by_base[base][0] if len(by_base.get(base, ())) == 1 else None

    return resolve


def placement_index(blocks):
    """Persist just the address resolver, without the geometries."""
    numbers = {key: list(rows) for key, rows in blocks.items()}
    by_base = defaultdict(list)
    for key in numbers:
        by_base[key.split("|")[0]].append(key)
    return dict(numbers=numbers, aliases=dict(by_base))


def from_placement_index(index):
    numbers = index["numbers"]
    return numbers, None, resolver(numbers, index["aliases"])


def summarize(streets, features, start, end):
    blocks, _, resolve = streets
    result = Activity(end)
    # Ticket issuance is evidence of activity regardless of its eventual disposition.
    for feature in features:
        row = feature["attributes"]
        local = issued_at(row)
        if local is None:
            continue
        day = local.date()
        if not start <= day <= end:
            continue
        result.rows += 1
        location = (row["location"] or "").strip()
        match = re.match(r"\s*(\d+)", location)
        key = resolve(location) if location else None
        if not key or not match:
            continue
        number = int(match.group(1)) // 100 * 100
        street_blocks = blocks[key]
        if number not in street_blocks:
            nearest = min(street_blocks, key=lambda b: abs(b - number))
            if abs(nearest - number) > 100:
                continue
            number = nearest
        result.add((key, number), day, local.hour, category(row["description"]), row["amount"])
    return result


def build(raw_streets, features, start, end):
    network = index(raw_streets)
    blocks, names, _ = network
    totals = (
        features if isinstance(features, Activity) else summarize(network, features, start, end)
    )
    totals.addresses = placement_index(blocks)
    streets = []
    for key in sorted(blocks, key=lambda k: names[k].most_common(1)[0][0]):
        street = {"name": names[key].most_common(1)[0][0], "blocks": []}
        for number in sorted(blocks[key]):
            info, id_ = blocks[key][number], (key, number)
            block = {
                "block": number,
                "from": info["from"],
                "to": info["to"],
                "lines": info["lines"],
            }
            totals.apply(id_, block)
            street["blocks"].append(block)
        streets.append(street)

    if not totals.blocks:
        raise ValueError("No ticket locations matched the street network")
    snapshot = {
        "version": 1,
        "city": "Syracuse, NY",
        "timeZone": "America/New_York",
        "weeks": WEEKS,
        "coverageStart": start.isoformat(),
        "coverageEnd": end.isoformat(),
        "generatedAt": datetime.now(UTC).replace(microsecond=0).isoformat(),
        "attribution": "City of Syracuse Open Data",
        "categories": CATEGORY_NAMES,
        "streets": streets,
    }
    return snapshot
