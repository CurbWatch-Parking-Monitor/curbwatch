"""Syracuse open data adapter derived from ios/Tools/build_risk_snapshot.py."""

import json
import re
import time
import urllib.parse
import urllib.request
from collections import Counter, defaultdict
from datetime import UTC, datetime, timedelta

TICKETS = (
    "https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/"
    "Parking_Violations_2023_Present/FeatureServer/0"
)
STREETS = (
    "https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/"
    "Syracuse_Ratings_Open_Data_Copy_2023/FeatureServer/0"
)
WEEKS = 52
HEADERS = {"User-Agent": "CurbWatch snapshot builder"}

# Outcomes that mean the ticket should not have been written; same rule as the backend.
EXCLUDED_OUTCOMES = ("dismiss", "void approved", "void pending", "appeal approved", "cancel")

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


def fetch_tickets(since):
    where = f"issued_date >= TIMESTAMP '{since:%Y-%m-%d} 00:00:00'"
    ids = sorted(request(TICKETS + "/query", where=where, returnIdsOnly="true")["objectIds"])
    rows = []
    for start in range(0, len(ids), 1000):
        batch = ids[start : start + 1000]
        page = request(
            TICKETS + "/query",
            objectIds=",".join(map(str, batch)),
            outFields="issued_date,location,description,status,amount",
            returnGeometry="false",
        )
        rows.extend(feature["attributes"] for feature in page["features"])
    if len(rows) != len(ids):
        raise RuntimeError(f"Ticket download incomplete: {len(rows)} of {len(ids)}")
    return rows


def build():
    raw_streets = fetch_streets()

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

    def resolve(location):
        key = street_key(location)
        if key in blocks:
            return key
        base = key.split("|")[0]
        return by_base[base][0] if len(by_base.get(base, ())) == 1 else None

    tickets = fetch_tickets(datetime.now() - timedelta(days=WEEKS * 7 + 14))
    parsed = []
    for row in tickets:
        if row["issued_date"] is None:
            continue
        if any(word in (row["status"] or "").casefold() for word in EXCLUDED_OUTCOMES):
            continue
        # The export stores Syracuse wall-clock time labelled as UTC.
        local = datetime.fromtimestamp(row["issued_date"] / 1000, UTC).replace(tzinfo=None)
        parsed.append((local, row))
    latest = max(local.date() for local, _ in parsed)
    if (latest - min(local.date() for local, _ in parsed)).days < 7 * WEEKS:
        raise ValueError("Source does not span the required history")
    end = latest - timedelta(days=1)  # the newest day may still be filling in
    start = end - timedelta(days=WEEKS * 7 - 1)

    # Bit i of a mask = the i-th most recent comparable date for that weekday.
    weekday_end = {}
    for offset in range(7):
        day = end - timedelta(days=offset)
        weekday_end[day.weekday()] = day

    masks = defaultdict(lambda: defaultdict(int))
    totals, fines, cats = Counter(), defaultdict(list), defaultdict(Counter)
    for local, row in parsed:
        day = local.date()
        if not start <= day <= end:
            continue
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
        weeks_ago = (weekday_end[day.weekday()] - day).days // 7
        slot = day.weekday() * 24 + local.hour  # Monday 00:00 = slot 0
        masks[(key, number)][slot] |= 1 << weeks_ago
        totals[(key, number)] += 1
        cats[(key, number)][category(row["description"])] += 1
        if row["amount"] is not None:
            fines[(key, number)].append(float(row["amount"]))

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
            if totals[id_]:
                block["tickets"] = totals[id_]
                block["fine"] = round(sum(fines[id_]) / len(fines[id_])) if fines[id_] else None
                block["cats"] = [[c, n] for c, n in cats[id_].most_common()]
                block["slots"] = sorted([slot, mask] for slot, mask in masks[id_].items())
            street["blocks"].append(block)
        streets.append(street)

    if not totals:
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
