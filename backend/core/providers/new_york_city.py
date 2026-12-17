"""52 complete weeks of NYC parking activity. No vehicle identifiers in the map."""

import re
from collections import defaultdict
from datetime import UTC, date, datetime, timedelta
from functools import lru_cache
from itertools import product
from zoneinfo import ZoneInfo

from ..import_errors import ImportValidationError
from . import nyc_source as source
from .rollups import Activity

CODE = "us-ny-new-york-city"
ZONE = ZoneInfo("America/New_York")
BOROUGHS = {"1": "Manhattan", "2": "Bronx", "3": "Brooklyn", "4": "Queens", "5": "Staten Island"}
COUNTY = {
    alias: index
    for index, names in zip(
        BOROUGHS,
        [
            "NY MN MANHATTAN",
            "BX BRONX",
            "K BK KINGS BROOKLYN",
            "Q QN QNS QUEENS",
            "R ST RICH RICHMOND SI",
        ],
        strict=True,
    )
    for alias in names.split()
}
# DOF parking codes only. Exclude mobile MTA, speed, red-light and other camera events.
CATEGORIES = {
    "Street cleaning": (21,),
    "Meter & time limit": (31, 32, 35, 37, 38, 39, 42, 44, 69),
    "No parking or standing": (
        4,
        6,
        10,
        11,
        13,
        14,
        16,
        17,
        18,
        19,
        20,
        22,
        23,
        24,
        25,
        26,
        28,
        30,
        45,
        47,
        64,
        65,
        77,
        78,
        79,
        81,
        85,
        86,
        89,
    ),
    "Registration & inspection": (70, 71, 72, 73, 74, 75, 76, 83),
    "Fire hydrant": (40,),
    "Double parking": (46,),
    "Access & obstruction": (27, 48, 49, 50, 51, 52, 53, 55, 56, 67, 96, 98),
    "Other parking": (33, 41, 58, 59, 60, 61, 62, 63, 66, 68, 80, 82, 84, 87, 91, 92, 93, 97, 99),
}
BY_CODE = {str(v): i for i, codes in enumerate(CATEGORIES.values()) for v in codes}
WORDS = {
    "EAST": "E",
    "WEST": "W",
    "NORTH": "N",
    "SOUTH": "S",
    "STREET": "ST",
    "AVENUE": "AVE",
    "AV": "AVE",
    "PLACE": "PL",
    "BOULEVARD": "BLVD",
    "ROAD": "RD",
    "DRIVE": "DR",
    "PARKWAY": "PKWY",
    "TERRACE": "TER",
    "COURT": "CT",
    "HIGHWAY": "HWY",
    "LANE": "LN",
    "SQUARE": "SQ",
}


@lru_cache(maxsize=32000)
def street_name(value):
    text = re.sub(r"(\d+)(ST|ND|RD|TH)\b", r"\1", value.upper().replace(".", ""))
    return " ".join(WORDS.get(word, word) for word in text.split())


@lru_cache(maxsize=5000)
def local_hour(text):
    match = re.fullmatch(r"(\d{1,2}):?(\d\d)([AP])", text.strip().upper())
    if not match or int(match[2]) >= 60 or not 1 <= int(match[1]) <= 12:
        return None
    return int(match[1]) % 12 + (12 if match[3] == "P" else 0)


def house_number(value):
    # Keep the Queens street prefix separate. 81-02 and 8102 are different addresses.
    if value.isdigit():
        return "", int(value)
    prefix, _, number = value.partition("-")
    if prefix.isdigit() and number.isdigit() and len(number) <= 3:
        return "hyphen", int(prefix) * 1000 + int(number)
    return None


def geometry(wkt):
    if not wkt.startswith("MULTILINESTRING"):
        return []
    lines = []
    for path in re.findall(r"\(([^()]+)\)", wkt):
        points = []
        for pair in path.split(","):
            x, y = map(float, pair.split())
            if not (-74.3 < x < -73.6 and 40.4 < y < 41):
                raise ImportValidationError("NYC centerline outside city bounds")
            points.extend((round(x, 6), round(y, 6)))
        if len(points) >= 4:
            lines.append(points)
    return lines


class StreetIndex:
    def __init__(self, roads):
        self.blocks = {}
        self.ranges = defaultdict(list)
        self.by_name = defaultdict(set)
        self.between = defaultdict(set)
        self.names = {}
        junctions = defaultdict(set)
        endpoints = {}
        codes = {}
        labels = {}
        seen = set()
        for physical, boro, b5, name, ll, lh, rl, rh, kind, status, wkt in roads:
            if (
                kind != "1"
                or status != "2"
                or boro not in BOROUGHS
                or not name
                or not physical.isdigit()
            ):
                continue
            if not b5.isdigit() or len(b5) != 6 or b5[0] != boro:
                continue
            lines = geometry(wkt)
            if not lines:
                continue
            key = int(physical)
            if key in seen:
                self.blocks.pop(key, None)
                continue
            seen.add(key)
            code = int(b5[1:])
            name = " ".join(name.split())
            normalized = street_name(name)
            self.names[key] = normalized
            self.by_name[boro, normalized].add(code)
            codes[key] = (boro, code)
            labels[boro, code] = name
            limits = []
            for first, last in [(ll, lh), (rl, rh)]:
                a, b = house_number(first), house_number(last)
                if not a or not b or a[0] != b[0] or not min(a[1], b[1]):
                    continue
                start, end = sorted([a[1], b[1]])
                parity = start % 2 if start % 2 == end % 2 else None
                self.ranges[boro, code, a[0]].append((start, end, parity, key))
                limits.extend(((a[1], first), (b[1], last)))
            low = min(limits)[1] if limits else ""
            high = max(limits)[1] if limits else ""
            endpoints[key] = (tuple(lines[0][:2]), tuple(lines[-1][-2:]))
            for point in endpoints[key]:
                junctions[boro, point].add(code)
            self.blocks[key] = (
                boro,
                name,
                dict(
                    segment=key,
                    block=0,
                    lines=lines,
                    **{"from": low, "to": high if low != high else ""},
                ),
            )
        for key, (boro, code) in codes.items():
            if key not in self.blocks:
                continue
            a, b = endpoints[key]
            if not self.blocks[key][2]["from"]:
                for point, field in [(a, "from"), (b, "to")]:
                    others = junctions[boro, point] - {code}
                    if len(others) == 1:
                        self.blocks[key][2][field] = labels[boro, next(iter(others))]
            for x, y in product(junctions[boro, a], junctions[boro, b]):
                if code not in (x, y) and x != y:
                    self.between[boro, code, min(x, y), max(x, y)].add(key)

    def resolve(self, boro, street, cross_a, cross_b, label, house):
        name = street_name(label)
        if not name:
            return None, "missing_street"
        if street.isdigit() and int(street):
            code = int(street)
            method = "street_code"
        else:
            options = self.by_name.get((boro, name), ())
            if len(options) != 1:
                return None, "unknown_street"
            code = next(iter(options))
            method = "street_name"
        address = house_number(house)
        if address and address[1]:
            prefix, n = address
            keys = {
                key
                for lo, hi, parity, key in self.ranges.get((boro, code, prefix), ())
                if lo <= n <= hi and (parity is None or parity == n % 2)
            }
        else:
            if not cross_a.isdigit() or not cross_b.isdigit():
                return None, "missing_address"
            a, b = sorted((int(cross_a), int(cross_b)))
            keys = self.between.get((boro, code, a, b), ())
            method = "cross_streets"
        if len(keys) != 1:
            return None, "ambiguous" if keys else "no_range"
        key = next(iter(keys))
        if key not in self.blocks or self.names[key] != name:
            return None, "conflict"
        return key, method


def identify(record):
    ticket, issued, *_ = record
    if not ticket.isdigit() or int(ticket) == 0:
        raise ImportValidationError("Missing NYC summons")
    return ticket, date.fromisoformat(issued[:10]) if issued else None, None


def summarize(streets, features, start, end, review=None, *, check_duplicates=False):
    # During archive imports the staging primary key already checks uniqueness.
    seen = set()
    result = Activity(end)
    for record in features:
        ticket, issued, violation, county, street, ca, cb, label, house, clock = record
        category = BY_CODE.get(violation)
        if category is None:
            result.methods["excluded_code"] += 1
            continue
        if check_duplicates:
            number = int(identify(record)[0])
            if number in seen:
                raise ImportValidationError("Duplicate NYC parking summons in release")
            seen.add(number)
        day = date.fromisoformat(issued[:10])
        if not start <= day <= end:
            raise ImportValidationError("NYC issue outside requested window")
        result.rows += 1
        boro = COUNTY.get(county.upper())
        if not boro:
            result.methods["unknown_county"] += 1
            continue
        result.days[boro + issued[:10]] += 1
        result.total[boro] += 1
        hour = local_hour(clock)
        if hour is None:
            result.methods["bad_time"] += 1
            continue
        key, method = streets.resolve(boro, street, ca, cb, label, house)
        result.methods[method] += 1
        if key is None:
            continue
        if review:
            review(boro, key, method, record)
        result.mapped[boro] += 1
        result.add(key, day, hour, category)
    return result


def build(streets, features, start, end, review=None):
    if (end - start).days != 363:
        raise ImportValidationError("Expected 52 complete weeks")
    totals = (
        features
        if isinstance(features, Activity)
        else summarize(streets, features, start, end, review, check_duplicates=True)
    )
    report = placement(totals, start)
    result = defaultdict(list)
    for key, (boro, name, details) in sorted(streets.blocks.items()):
        block = details.copy()
        totals.apply(key, block)
        result[f"{name} · {BOROUGHS[boro]}"].append(block)
    snapshot = dict(
        version=1,
        city="New York City, NY",
        timeZone=ZONE.key,
        weeks=52,
        coverageStart=start.isoformat(),
        coverageEnd=end.isoformat(),
        generatedAt=datetime.now(UTC).replace(microsecond=0).isoformat(),
        attribution="NYC Open Data · Department of Finance and NYC Centerline",
        categories=list(CATEGORIES),
        streets=[dict(name=name, blocks=blocks) for name, blocks in sorted(result.items())],
    )
    return snapshot, report


def validate_release(report):
    if report["eligible"] < 1_000_000 or report["mapped"] < 0.6 * report["eligible"]:
        raise ImportValidationError("Insufficient NYC parking coverage")
    for name, metrics in report["boroughs"].items():
        if metrics["days"] != 364 or metrics["placed"] < metrics["total"] * 0.5:
            raise ValueError(f"Insufficient coverage for {name}")


def stage(previous=None):
    release = source.release(datetime.now(ZONE).date(), previous)
    if release is None:
        return None
    start, end, versions = release
    paths, counts = source.verified_files(start, end, versions)
    roads, *issues = [source.verified_rows(p, n) for p, n in zip(paths, counts, strict=True)]
    streets = StreetIndex(roads)
    snapshot, report = build(streets, (row for dataset in issues for row in dataset), start, end)
    validate_release(report)
    if source.versions(list(versions)) != versions:
        raise ImportValidationError("NYC data changed during map build")
    report.update(rows=sum(counts[1:]), blocks=len(streets.blocks), coverage_end=end.isoformat())
    return snapshot, report


def placement(totals, start):
    calendar = [(start + timedelta(days=i)).isoformat() for i in range(364)]
    return dict(
        eligible=totals.rows,
        mapped=totals.mapped.total(),
        methods=dict(totals.methods),
        boroughs={
            name: dict(
                total=totals.total[b],
                placed=totals.mapped[b],
                days=sum(totals.days[b + d] > 0 for d in calendar),
                min_daily=min(totals.days[b + d] for d in calendar),
            )
            for b, name in BOROUGHS.items()
        },
    )
