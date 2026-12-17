"""Countywide issuance archive, with weekday-only street history in downtown Bethesda."""

import json
import re
from collections import Counter, defaultdict
from datetime import UTC, datetime

from django.contrib.gis.geos import GEOSGeometry, LineString

from ..import_errors import ImportValidationError
from . import montgomery_source as source

CODE = "us-md-montgomery-county"
NAME = "Montgomery County, MD"
CATEGORIES = {
    "Expired meter": {"050"},
    "Time limit": {"005", "007"},
    "Registration": {"002"},
    "Rush hour": {"017"},
    "No stopping or standing": {"023", "031", "032"},
    "Parking restrictions": {"003", "034", "035", "054"},
    "Sidewalk or crosswalk": {"010", "012", "020", "059"},
    "Other": set(),
}
BY_CODE = {code: i for i, codes in enumerate(CATEGORIES.values()) for code in codes}
OFF_STREET = {"018", "036", "037", "038", "039", "041", "042", "045", "046", "047", "048", "057"}


class StreetIndex:
    def __init__(self, roads, district):
        boundary = GEOSGeometry(json.dumps(district))
        if boundary.geom_type not in ("Polygon", "MultiPolygon") or not boundary.valid:
            raise ImportValidationError("Invalid Bethesda district")
        self.lines = defaultdict(list)
        self.ranges = defaultdict(list)
        for road in roads:
            if not (name := road.get("istreet")):
                continue
            shape = road["the_geom"]
            if shape["type"] != "MultiLineString":
                raise ImportValidationError("Unexpected Montgomery County road geometry")
            for line in shape["coordinates"]:
                if not boundary.contains(LineString(line).interpolate_normalized(0.5)):
                    continue
                keys = set()
                for side in ("l", "r"):
                    start, end = sorted(int(road.get(f"{side}_{k}_add", 0)) for k in ("f", "t"))
                    if start <= 0 or start // 100 != end // 100:
                        continue
                    key = name, start // 100 * 100
                    self.ranges[key].append((start, end))
                    keys.add(key)
                for key in keys:
                    self.lines[key].append([round(v, 6) for p in line for v in p])

    def resolve(self, row):
        if row.get("parking_division") not in ("02", "2"):
            return None, "other_division"
        location = row["ticket_location"]
        if re.match(r"^G\d", location):
            return None, "garage"
        if re.match(r"^(L\d|LOT )", location):
            return None, "lot"
        if row["violation_code"] in OFF_STREET or " OFF" in row["violation_description"]:
            return None, "off_street"
        if row["violation_description"].startswith("WARN"):
            return None, "warning"
        match = re.fullmatch(r"(\d+) (.+)", location)
        if not match:
            return None, "unaddressed"
        number = int(match[1])
        key = match[2], number // 100 * 100
        if key not in self.lines:
            return None, "unmatched"
        if not any(lo <= number <= hi for lo, hi in self.ranges[key]):
            return None, "outside_range"
        return key, "mapped"

    def features(self, rows):
        for row in rows:
            # Keep a stable, allowlisted source record separate from placement.
            attributes = {key: row.get(key, "") for key in source.FIELDS.split(",")}
            key, method = self.resolve(attributes)
            feature = {"attributes": attributes, "placement": method}
            if key:
                feature.update(street=key[0], block=key[1])
            yield feature


def identify(feature):
    row = feature["attributes"]
    if not all(row.get(k) for k in ("ticket_location", "violation_code", "violation_description")):
        raise ImportValidationError("Incomplete Montgomery County ticket")
    return row["ticket_number"].strip(), source.issue_date(row["date_time"]), None


def build(streets, features, start, end, versions):
    methods = Counter()
    weekdays = defaultdict(lambda: [0] * 7)
    categories = defaultdict(Counter)
    for feature in features:
        _, day, _ = identify(feature)
        if not start <= day <= end:
            raise ImportValidationError("Ticket outside Montgomery County fiscal year")
        methods[feature["placement"]] += 1
        if feature["placement"] == "mapped":
            key = feature["street"], feature["block"]
            weekdays[key][day.weekday()] += 1
            code = feature["attributes"]["violation_code"]
            categories[key][BY_CODE.get(code, len(CATEGORIES) - 1)] += 1
    mapped = methods["mapped"]
    candidates = mapped + methods["unmatched"] + methods["outside_range"]
    if not mapped or mapped < 0.7 * candidates or weekdays.keys() - streets.lines.keys():
        raise ImportValidationError("Insufficient Bethesda placement coverage")
    result = defaultdict(list)
    for key, lines in sorted(streets.lines.items()):
        name, number = key
        days = weekdays[key]
        result[name].append(
            dict(
                block=number,
                lines=sorted(lines),
                tickets=sum(days),
                weekdays=days,
                cats=sorted(categories[key].items(), key=lambda pair: (-pair[1], pair[0])),
                **{"from": "", "to": ""},
            )
        )
    snapshot = dict(
        version=2,
        city=NAME,
        timeZone=source.ZONE.key,
        weeks=0,
        coverageStart=str(start),
        coverageEnd=str(end),
        generatedAt=datetime.fromtimestamp(max(versions.values()), UTC).isoformat(),
        attribution="Montgomery County DOT · Downtown Bethesda · Weekday counts only",
        categories=list(CATEGORIES),
        streets=[dict(name=name.title(), blocks=blocks) for name, blocks in result.items()],
    )
    report = dict(
        rows=methods.total(),
        mapped=mapped,
        methods=dict(methods),
        observed_blocks=sum(any(days) for days in weekdays.values()),
        observed_streets=sum(any(b["tickets"] for b in blocks) for blocks in result.values()),
    )
    return snapshot, report
