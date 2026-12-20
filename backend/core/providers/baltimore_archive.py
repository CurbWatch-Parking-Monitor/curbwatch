"""Baltimore parking citations and unambiguous hundred-block placements."""

import re
from collections import defaultdict
from datetime import UTC, datetime, timedelta
from functools import lru_cache

from ..import_errors import ImportValidationError
from .baltimore import CODES, issue_time
from .rollups import Activity

CATEGORIES = (
    "Meter & time limit",
    "Street cleaning",
    "Permit only",
    "Expired tags",
    "No parking zone",
    "Fire hydrant",
    "Accessible spot",
    "Other",
)
CATEGORY = {
    18: 0,
    27: 1,
    11: 2,
    50: 2,
    51: 2,
    52: 2,
    22: 3,
    8: 4,
    12: 4,
    17: 5,
    26: 6,
}


def identify(feature):
    row = feature["attributes"]
    number, ms = row["Citation"], row["ViolDate"]
    if (
        not isinstance(number, str)
        or not re.fullmatch(r"[A-Za-z0-9-]{1,80}", number)
        or row["ViolCode"] not in CODES
        or (ms is not None and (type(ms) is not int or not 0 < ms < 4102444800000))
        or (row["Address"] is not None and not isinstance(row["Address"], str))
        or (row["ViolFine"] is not None and type(row["ViolFine"]) not in (int, float))
    ):
        raise ImportValidationError("Invalid Baltimore parking citation")
    # Preserve the city's code verbatim. It is not a verified payment.
    status = row.get("GeneralStatus")
    if status is not None and not isinstance(status, str):
        raise ImportValidationError("Invalid Baltimore general status")
    return number, issue_time(ms).date() if ms is not None else None, status


def normalize(value):
    return " ".join(value.upper().replace(".", "").split())


# Finance abbreviates names as well as street types. Keep the city's original
# centerline labels for display and use these equivalents only during lookup.
STREET_TYPES = {
    "AL": "ALY",
    "ALLEY": "ALY",
    "AV": "AVE",
    "AVENUE": "AVE",
    "BL": "BLVD",
    "BOULEVARD": "BLVD",
    "CIRCLE": "CIR",
    "COURT": "CT",
    "DRIVE": "DR",
    "HIGHWAY": "HWY",
    "LANE": "LN",
    "PARKWAY": "PKWY",
    "PLACE": "PL",
    "ROAD": "RD",
    "SQUARE": "SQ",
    "STREET": "ST",
    "TERR": "TER",
    "TERRACE": "TER",
}
NAME_PARTS = {"ST": "SAINT", "MT": "MOUNT", "HGTS": "HEIGHTS", "HTS": "HEIGHTS"}


def street_label(text):
    parts = text.split()
    if not parts:
        return ""
    if parts[-2:] == ["BROADWAY", "ST"] or parts[-2:] == ["BROADWAY", "STREET"]:
        # The city labels both directions of Broadway without a street type.
        parts.pop()
    head = [NAME_PARTS.get(w, w) for w in parts[:-1]]
    return " ".join([*head, STREET_TYPES.get(parts[-1], parts[-1])])


@lru_cache(maxsize=65536)
def address(value):
    match = re.fullmatch(
        r"(?:[NSEWO]/S )?(U/?B|UNIT|[0-9]{1,5}) (?:(?:BLK|BLOCK) (?:OF )?)?(.+)",
        normalize(value or ""),
    )
    if not match or {"LOT", "GARAGE"} & set(match[2].split()):
        return None
    number = int(match[1]) // 100 * 100 if match[1].isdigit() else 0
    return street_label(match[2]), number


def covered_blocks(row, number):
    # A centerline can span several hundreds (e.g. 900–1099 Aliceanna).
    # Check each side independently. Zero often means no addresses on that side.
    numbers = {number}
    for side in ("l", "r"):
        first, last = row.get("fradd" + side), row.get("toadd" + side)
        if not first or not last:
            continue
        low, high = sorted((first, last))
        # Reject implausible spans such as 1255–4399 on one short segment.
        if 0 < low <= high <= 99999 and high - low <= 500 and low // 100 * 100 <= number <= high:
            numbers.update(range(low // 100 * 100, high + 1, 100))
    return numbers


class StreetIndex:
    def __init__(self, roads):
        self.blocks = {}
        self.lookup = defaultdict(set)
        self.without_type = defaultdict(set)
        for feature in roads:
            row = feature["attributes"]
            raw = row["block_num"] or ""
            if not raw.isdigit() or not row["feanme"]:
                continue
            number = int(raw) // 100 * 100
            base = normalize(" ".join(filter(None, (row["feanme"], row["featype"], row["dirsuf"]))))
            name = normalize(f"{row['dirpre'] or ''} {base}")
            key = f"{number} {name}"
            _, block = self.blocks.setdefault(
                key, (name, {"block": number, "lines": [], "from": "", "to": ""})
            )
            for path in feature["geometry"]["paths"]:
                if len(path) < 2 or any(not (-77 < x < -76 and 39 < y < 40) for x, y in path):
                    raise ImportValidationError("Invalid Baltimore centerline")
                block["lines"].append([round(v, 6) for point in path for v in point])
            numbers = covered_blocks(row, number)
            for label in {street_label(base), street_label(name)}:
                for hundred in numbers:
                    self.lookup[label, hundred].add(key)
            if row["featype"] and not row["dirsuf"]:
                for prefix in {row["dirpre"], None}:
                    short = normalize(f"{prefix or ''} {row['feanme']}")
                    for hundred in numbers:
                        self.without_type[street_label(short), hundred].add(key)
        if not self.blocks:
            raise ImportValidationError("Empty Baltimore street network")

    def resolve(self, location):
        parsed = address(location)
        if not parsed:
            return None
        matches = self.lookup.get(parsed) or self.without_type.get(parsed)
        if not matches:
            return None
        if len(matches) == 1:
            return next(iter(matches))
        # Ranges may overlap a neighboring segment on the same street. Prefer
        # the named hundred there, but never choose between different streets.
        names = {self.blocks[key][0] for key in matches}
        if len(names) == 1:
            exact = f"{parsed[1]} {next(iter(names))}"
            if exact in matches:
                return exact
        return None


def summarize(streets, features, start, end):
    totals = Activity(end)
    for feature in features:
        row = feature["attributes"]
        if row["ViolDate"] is None:
            continue
        issued = issue_time(row["ViolDate"])
        day = issued.date()
        if not start <= day <= end:
            continue
        totals.rows += 1
        totals.days[str(day)] += 1
        key = streets.resolve(row["Address"])
        if key:
            totals.mapped["address"] += 1
            totals.add(
                key,
                day,
                issued.hour,
                CATEGORY.get(int(row["ViolCode"]), len(CATEGORIES) - 1),
                row["ViolFine"],
            )
    return totals


def validate(totals):
    # A missing week must not become a week of apparent zero enforcement.
    for week in range(52):
        if not any(totals.days[str(totals.end - timedelta(days=7 * week + d))] for d in range(7)):
            raise ImportValidationError("Missing Baltimore parking week")
    if totals.mapped.total() < totals.rows * 0.5:
        raise ImportValidationError("Baltimore parking placement coverage too low")


def build(streets, totals, start, end):
    validate(totals)
    grouped = defaultdict(list)
    for key, (name, details) in streets.blocks.items():
        block = details.copy()
        totals.apply(key, block)
        if "cats" in block:
            block["cats"].sort(key=lambda pair: (-pair[1], pair[0]))
        grouped[name].append(block)
    return dict(
        version=1,
        city="Baltimore City, MD",
        timeZone="America/New_York",
        weeks=52,
        coverageStart=str(start),
        coverageEnd=str(end),
        generatedAt=datetime.now(UTC).isoformat(),
        attribution="Open Baltimore · Parking and Moving Citations (parking only) and Street Centerline",
        categories=list(CATEGORIES),
        streets=[
            dict(name=name, blocks=sorted(blocks, key=lambda b: b["block"]))
            for name, blocks in sorted(grouped.items())
        ],
    )
