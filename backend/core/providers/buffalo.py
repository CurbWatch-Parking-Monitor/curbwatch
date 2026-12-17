"""Buffalo parking summonses issued. The city feed contains no vehicle registrations."""

import math
import re
from collections import defaultdict
from datetime import UTC, datetime
from functools import lru_cache

from ..import_errors import ImportValidationError
from .buffalo_source import DAY, ZONE, issue_date
from .rollups import Activity

CODE = "us-ny-buffalo"
CATEGORIES = (
    "Alternate parking",
    "Winter bus route",
    "Meter & time limit",
    "Registration & inspection",
    "No parking zone",
    "Fire hydrant",
    "Sidewalk & crosswalk",
    "Accessible spot",
    "Other",
)
TYPES = {
    "STREET": "ST",
    "AVENUE": "AVE",
    "AV": "AVE",
    "ROAD": "RD",
    "PLACE": "PL",
    "PARKWAY": "PKWY",
    "DRIVE": "DR",
    "BOULEVARD": "BLVD",
    "CIRCLE": "CIR",
    "TERRACE": "TER",
    "LANE": "LN",
    "COURT": "CT",
    "SQUARE": "SQ",
    "ALLEY": "ALY",
}
DIRECTIONS = {"NORTH": "N", "SOUTH": "S", "EAST": "E", "WEST": "W"}
ORDINALS = "FIRST SECOND THIRD FOURTH FIFTH SIXTH SEVENTH EIGHTH NINTH TENTH ELEVENTH TWELFTH THIRTEENTH FOURTEENTH FIFTEENTH SIXTEENTH SEVENTEENTH EIGHTEENTH NINETEENTH TWENTIETH".split()


@lru_cache(maxsize=8192)
def street_name(raw):
    parts = (raw or "").upper().replace(".", "").split()
    if not parts:
        return ""
    # Ticket writers use both FERRY WEST and WEST FERRY. Preserve North St as a name.
    if len(parts) > 1 and parts[-1] in DIRECTIONS:
        parts.insert(0, DIRECTIONS[parts.pop()])
    if len(parts) > 1:
        parts[-1] = TYPES.get(parts[-1], parts[-1])
        if len(parts) > 2 or parts[-1] not in TYPES.values():
            parts[0] = DIRECTIONS.get(parts[0], parts[0])
    if parts[0] in ORDINALS:
        n = ORDINALS.index(parts[0]) + 1
        parts[0] = f"{n}" + {1: "ST", 2: "ND", 3: "RD"}.get(n, "TH")
    return " ".join(parts)


def street_key(raw):
    name = street_name(raw)
    base, _, suffix = name.rpartition(" ")
    return base if base and suffix in TYPES.values() else name


def category(description):
    text = (description or "").upper()
    if text == "ALTERNATE PARKING":
        return 0
    if text.startswith("BUS RT. NO PARKING"):
        return 1
    if "METER" in text or "TIME LIMIT" in text:
        return 2
    if "INSPECTION" in text or "REGISTRATION" in text or "PLATE" in text:
        return 3
    if text.startswith(("NO PARKING", "NO STANDING", "NO STOPPING")):
        return 4
    if "HYDRANT" in text:
        return 5
    if "SIDEWALK" in text or "CROSSWALK" in text:
        return 6
    if "HANDICAP" in text:
        return 7
    return len(CATEGORIES) - 1


def issue_hour(value):
    match = re.fullmatch(r"(0?[1-9]|1[0-2]):[0-5]\d:[0-5]\d\s*(AM|PM)", value or "")
    if match:
        return int(match[1]) % 12 + (12 if match[2] == "PM" else 0)
    return None


def identify(feature):
    row = feature["attributes"]
    return row["summno"].strip(), issue_date(row["summdt"]), None


def near(lines, lon, lat):
    # Local equirectangular projection, point to segment distance in metres.
    sx = 111195 * math.cos(math.radians(lat))
    for line in lines:
        x, y = (line[0] - lon) * sx, (line[1] - lat) * 111195
        for i in range(2, len(line), 2):
            u, v = (line[i] - lon) * sx, (line[i + 1] - lat) * 111195
            dx, dy = u - x, v - y
            t = min(1, max(0, -(x * dx + y * dy) / (dx * dx + dy * dy or 1)))
            if math.hypot(x + t * dx, y + t * dy) <= 40:
                return True
            x, y = u, v
    return False


class StreetIndex:
    def __init__(self, roads):
        self.blocks = {}
        self.ranges = defaultdict(list)
        seen = set()
        for road in roads:
            key = int(road["nysstreetid"])
            if key <= 0 or key in seen:
                raise ImportValidationError("Invalid or duplicate Buffalo segment")
            seen.add(key)
            if road["status"] != "Active":
                continue
            label = road["label"].strip()
            aliases = {street_name(label), street_name(road["completestreetname"])}
            if road.get("posttype"):
                aliases.update(name.rsplit(" ", 1)[0] for name in tuple(aliases))
            numbers = []
            for side in ("left", "right"):
                if road.get(side + "citytownname") != "Buffalo":
                    continue
                parity = road.get(side + "parity")
                if parity not in ("E", "O", "B"):
                    continue
                lo, hi = sorted(int(road[side + part + "address"]) for part in ("from", "to"))
                if lo < 1:
                    continue
                numbers.append(lo)
                for alias in aliases - {""}:
                    self.ranges[alias].append((lo, hi, parity, key))
            if not numbers:
                continue
            geom = road["the_geom"]
            if geom["type"] != "MultiLineString" or not geom["coordinates"] or not label:
                raise ImportValidationError("Invalid Buffalo road geometry")
            lines = []
            for path in geom["coordinates"]:
                if len(path) < 2 or any(not (-79 < x < -78 and 42 < y < 43.5) for x, y in path):
                    raise ImportValidationError("Invalid Buffalo road coordinates")
                lines.append([round(n, 6) for pair in path for n in pair])
            self.blocks[key] = (
                label,
                {"block": min(numbers), "segment": key, "from": "", "to": "", "lines": lines},
            )
        if not self.blocks:
            raise ImportValidationError("No Buffalo road segments")

    def resolve(self, row):
        raw = row["violation_address_number"].strip()
        if not raw.isdecimal() or not (number := int(raw)):
            return None, "invalid_number"
        name = street_name(row["violation_street"])
        parity = "O" if number % 2 else "E"
        keys = {
            key
            for lo, hi, side, key in self.ranges.get(name, ())
            if lo <= number <= hi and side in (parity, "B")
        }
        if len(keys) != 1:
            return None, "ambiguous" if keys else "unmatched"
        key = keys.pop()
        try:
            lon, lat = float(row["longitude"]), float(row["latitude"])
        except (TypeError, ValueError):
            return None, "missing_point"
        if not (-79 < lon < -78 and 42 < lat < 43.5) or not near(
            self.blocks[key][1]["lines"], lon, lat
        ):
            return None, "conflicting_point"
        return key, "address_and_point"


def summarize(streets, features, start, end):
    totals = Activity(end)
    for feature in features:
        row = feature["attributes"]
        day = issue_date(row["summdt"])
        if not start <= day <= end:
            continue
        district = row["council_district"] or "Unknown"
        totals.total[district] += 1
        totals.rows += 1
        totals.days[str(day)] += 1
        hour = issue_hour(row["viotime"])
        if hour is None:
            totals.methods["invalid_time"] += 1
            continue
        key, method = streets.resolve(row)
        totals.methods[method] += 1
        if key:
            totals.mapped[district] += 1
            totals.days["mapped:" + str(day)] += 1
            totals.add(key, day, hour, category(row["viodesc"]))
    return totals


def build(streets, totals, start, end, versions):
    report = placement(totals, start, end, versions, len(streets.blocks))
    weeks = len(report["weekly"])
    result = defaultdict(list)
    for key, (name, details) in sorted(streets.blocks.items()):
        block = details.copy()
        totals.apply(key, block, fines=False)
        if "cats" in block:
            # The CSV and the database can enumerate equal-count categories in any order.
            block["cats"].sort(key=lambda pair: (-pair[1], pair[0]))
        result[name].append(block)
    snapshot = dict(
        version=1,
        city="Buffalo, NY",
        timeZone=ZONE.key,
        weeks=weeks,
        coverageStart=str(start),
        coverageEnd=str(end),
        generatedAt=datetime.fromtimestamp(max(versions.values()), UTC).isoformat(),
        attribution="OpenData Buffalo · Parking Summonses issued and Highways and Roadways",
        categories=list(CATEGORIES),
        streets=[
            dict(name=name, blocks=sorted(blocks, key=lambda b: b["block"]))
            for name, blocks in sorted(result.items())
        ],
    )
    return snapshot, report


def placement(totals, start, end, versions, block_count):
    weeks, remainder = divmod((end - start).days + 1, 7)
    if remainder or not 4 <= weeks <= 52:
        raise ValueError("Invalid Buffalo map window")
    daily = {}
    weekly = {}
    for w in range(weeks):
        first = start + 7 * w * DAY
        rows = placed = 0
        for i in range(7):
            d = str(first + i * DAY)
            n, m = totals.days[d], totals.days["mapped:" + d]
            if not m or m > n:
                raise ValueError("Missing Buffalo daily placements")
            daily[d] = [n, m]
            rows += n
            placed += m
        if placed < 0.70 * rows:
            raise ValueError("Buffalo weekly placement below 70%")
        weekly[str(first)] = [rows, placed]
    return dict(
        versions=versions,
        coverage_start=str(start),
        coverage_end=str(end),
        rows=totals.rows,
        mapped=totals.mapped.total(),
        blocks=block_count,
        methods=dict(totals.methods),
        daily=daily,
        weekly=weekly,
        districts={key: [count, totals.mapped[key]] for key, count in totals.total.items()},
    )
