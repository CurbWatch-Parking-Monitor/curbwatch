"""Washington, DC historical parking activity. Private lookups live in dc_portal."""

import json
import re
from collections import Counter, defaultdict
from datetime import UTC, datetime, timedelta
from functools import lru_cache

from . import dc_source as source

CODE = "us-dc-washington"
WEEKS = 52
QUADRANTS = {1: "NW", 2: "NE", 3: "SE", 4: "SW"}
TYPES = {
    "STREET": "ST",
    "AVENUE": "AVE",
    "AV": "AVE",
    "ROAD": "RD",
    "BOULEVARD": "BLVD",
    "PLACE": "PL",
    "TERRACE": "TER",
    "DRIVE": "DR",
    "PARKWAY": "PKWY",
    "COURT": "CT",
    "CIRCLE": "CIR",
    "LANE": "LN",
    "SQUARE": "SQ",
}
CATEGORIES = {
    "Meter & time limit": ("P281", "P322", "P039"),
    "Street cleaning": ("P173",),
    "Registration & inspection": ("P170", "P168", "P113", "P172", "P112"),
    "No parking zone": ("P055", "P269", "P012", "P014", "P002"),
    "Rush hour": ("P259", "P159"),
    "Permit only": ("P003",),
    "Loading & bus zones": ("P031", "P007"),
    "Accessible spot": ("P304",),
    "Fire hydrant": ("P020",),
    "Other": (),
}
BY_CODE = {code: i for i, codes in enumerate(CATEGORIES.values()) for code in codes}


@lru_cache(maxsize=8192)
def street_name(display):
    words = (display or "").upper().replace(".", "").split()
    if len(words) < 2 or words[-1] not in QUADRANTS.values():
        return None
    words[-2] = TYPES.get(words[-2], words[-2])
    return " ".join(words)


def issue_hour(raw):
    text = str(raw).strip()
    if not re.fullmatch("[0-9]{1,4}", text):
        return None
    hour, minute = divmod(int(text), 100)
    return hour if hour < 24 and minute < 60 else None


def identify(feature):
    a = feature["attributes"]
    number = a["TICKET_NUMBER"]
    if not isinstance(number, str) or not number.strip():
        raise ValueError("Missing DC ticket number")
    return number.strip(), source.local_day(a["ISSUE_DATE"]), a["DISPOSITION_DESC"]


def fetch_tickets(layers):
    for index, (month, layer) in enumerate(layers.items()):
        yield from source.monthly_rows(month, layer, index < 2)


class StreetIndex:
    """Resolve MAR block and street-address identifiers to DDOT multipart lines."""

    def __init__(self, centroids, roads, addresses):
        links = {}
        blocks = {}
        conflicts = set()

        def link(mar, key, method):
            if mar is None or not key:
                return
            if mar in links and links[mar][0] != key:
                links[mar] = (None, "ambiguous_id")
            else:
                links[mar] = (key, method)

        for row in centroids:
            a = row["attributes"]
            key = a["BLOCKKEY"]
            name = street_name(a["ON_STREET_DISPLAY"])
            low, high = a["ADDRESS_RANGE_LOW"], a["ADDRESS_RANGE_HIGH"]
            if not key or not name or low is None or high is None or high < low or low < 0:
                continue
            if name.split()[-1] != a["ON_STREET_QUADRANT"]:
                continue
            link(a["MAR_ID"], key, "block")
            if key in blocks and blocks[key][:3] != (name, int(low), int(high)):
                conflicts.add(key)
            blocks[key] = (
                name,
                int(low),
                int(high),
                a["FROM_STREET_DISPLAY"] or "",
                a["TO_STREET_DISPLAY"] or "",
            )
        for row in addresses:
            a = row["attributes"]
            key = a["BLOCKKEY"]
            if key in blocks and blocks[key][0].split()[-1] == a["QUADRANT"]:
                link(a["MAR_ID"], key, "address")
        lines = defaultdict(list)
        for row in roads:
            a = row["attributes"]
            key = a["BLOCKKEY"]
            if key not in blocks or key in conflicts or str(a["ROADTYPE"]) != "1":
                continue
            quad = QUADRANTS.get(a["QUADRANT"])
            road = street_name(f"{a['STREETNAME']} {a['STREETTYPE'] or ''} {quad}")
            if road != blocks[key][0]:
                continue
            for path in (row.get("geometry") or {}).get("paths", []):
                if len(path) >= 2:
                    lines[key].append([round(c, 6) for xy in path for c in xy[:2]])
        # MAR can split a hundred block at a cross street. Keep the exact range
        # start so 1300 and 1350 remain separate in the v1 street/number key.
        counts = Counter(blocks[key][:2] for key in lines)
        self.blocks = {}
        self.ranges = defaultdict(list)
        # An unrenderable block can still make an address ambiguous.
        for key, (name, low, high, _, _) in blocks.items():
            self.ranges[name].append((low, high, key))
        self.links = links
        self.limits = {key: (lo, hi) for key, (_, lo, hi, _, _) in blocks.items()}
        for key in sorted(lines):
            name, low, high, begin, end = blocks[key]
            if counts[name, low] > 1:
                continue
            self.blocks[key] = (
                name,
                dict(block=low, lines=lines[key], **{"from": begin, "to": end}),
            )
        self.collisions = sum(n for n in counts.values() if n > 1)
        if not self.blocks:
            raise ValueError("No DC street geometry matched MAR")

    def resolve(self, a):
        location = (a.get("LOCATION") or "").strip().upper()
        key, method = self.links.get(a.get("MAR_ID"), (None, "unknown_id"))
        quad = re.search(r"\b(NW|NE|SW|SE)\b", location)
        if quad:
            location = location[: quad.end()]
        match = re.fullmatch(
            r"(?:(?:FRONT|SIDE|REAR|BLOCK)(?: OF)? |AT |ON )?(\d+|UNIT)\s+(?:(BLK|BLOCK)(?: OF)? )?(.+)",
            " ".join(location.split()),
        )
        name = street_name(match[3]) if match and quad else None
        if match:
            low = 1 if match[1] == "UNIT" else int(match[1])
            high = (
                low + 99 if (match[2] or location.startswith("BLOCK ")) and low % 100 == 0 else low
            )
        if key in self.blocks:
            expected = self.blocks[key][0]
            if quad and not expected.endswith(" " + quad[1]):
                return None, "conflicting_quadrant"
            if match and not quad:
                # A MAR link can disambiguate a missing quadrant, but must
                # still agree with the street printed on the ticket.
                street = re.split(r" (?:NORTH|SOUTH|EAST|WEST)(?: |BOUND|$)", match[3])[0]
                name = street_name(f"{street} {expected.split()[-1]}")
            if name and name != expected:
                return None, "conflicting_street"
            if match:
                begin, end = self.limits[key]
                if high < begin or low > end:
                    return None, "conflicting_number"
            return key, method
        if method == "ambiguous_id" or key:
            return None, "unresolved_block"
        # Only accept a complete, explicitly quadranted address and one range.
        if name:
            candidates = [k for lo, hi, k in self.ranges.get(name, ()) if lo <= high and low <= hi]
            if len(candidates) == 1 and candidates[0] in self.blocks:
                return candidates[0], "street_range"
        return None, "unplaced"


def fetch_streets():
    return StreetIndex(*source.street_sources())


def build(streets, features, start, end, report=None):
    masks = defaultdict(lambda: defaultdict(int))
    categories = defaultdict(Counter)
    fines = Counter()
    fine_counts = Counter()
    methods = Counter()
    quadrants = Counter()
    for feature in features:
        a = feature["attributes"]
        day = source.local_day(a["ISSUE_DATE"])
        if not day or not start <= day <= end:
            continue
        hour = issue_hour(a["ISSUE_TIME"])
        if hour is None:
            methods["invalid_time"] += 1
            continue
        key, method = streets.resolve(a)
        methods[method] += 1
        if not key:
            continue
        quadrants[streets.blocks[key][0].split()[-1]] += 1
        slot = day.weekday() * 24 + hour
        masks[key][slot] |= 1 << ((end - day).days // 7)
        categories[key][BY_CODE.get(a["VIOLATION_CODE"], len(CATEGORIES) - 1)] += 1
        if a["FINE_AMOUNT"] is not None:
            fines[key] += float(a["FINE_AMOUNT"])
            fine_counts[key] += 1
    if not masks:
        raise ValueError("No DC parking activity matched")
    result = defaultdict(list)
    for key, (name, details) in streets.blocks.items():
        block = details.copy()
        if key in masks:
            block.update(
                tickets=categories[key].total(),
                cats=categories[key].most_common(),
                slots=sorted(masks[key].items()),
                fine=round(fines[key] / fine_counts[key]) if fine_counts[key] else None,
            )
        result[name].append(block)
    if report is not None:
        report.update(
            methods=dict(methods),
            quadrants=dict(quadrants),
            mapped=quadrants.total(),
            collisions=streets.collisions,
            blocks=len(streets.blocks),
        )
    return dict(
        version=1,
        city="Washington, DC",
        timeZone=source.ZONE.key,
        weeks=((end - start).days + 1) // 7,
        coverageStart=start.isoformat(),
        coverageEnd=end.isoformat(),
        generatedAt=datetime.now(UTC).replace(microsecond=0).isoformat(),
        attribution="Open Data DC · DDOT and OCTO",
        categories=list(CATEGORIES),
        streets=[
            dict(name=name, blocks=sorted(blocks, key=lambda b: b["block"]))
            for name, blocks in sorted(result.items())
        ],
    )


def stage(stream=None, first=None, today=None):
    """Audit or spool the full feed. Do network I/O before acquiring any DB lock."""
    layers = source.months(today or datetime.now(source.ZONE).date(), first)
    end = source.month_end(max(layers))
    start = end - timedelta(weeks=WEEKS) + timedelta(days=1)
    streets = fetch_streets()
    totals = Counter()
    seen = set()
    days = Counter()
    report = {}

    def monitored():
        for row in fetch_tickets(layers):
            number, day, _ = identify(row)
            if number in seen:
                raise ValueError("Duplicate DC ticket number across the archive")
            seen.add(number)
            days[day] += 1
            totals["published"] += 1
            if stream is not None:
                stream.write(json.dumps(row, allow_nan=False, separators=(",", ":")) + "\n")
            if start <= day <= end:
                totals["window_total"] += 1
                yield row

    snapshot = build(streets, monitored(), start, end, report)
    if report["mapped"] < totals["window_total"] * 0.70 or len(report["quadrants"]) != 4:
        raise ValueError("DC placement coverage below publication threshold")
    history = dict(
        totals,
        first_issued=min(days).isoformat(),
        last_issued=max(days).isoformat(),
        window_unmapped=totals["window_total"] - report["mapped"],
        outcomes="all",
    )
    report.update(
        history=history,
        months={month.isoformat(): count for month, (_, count) in layers.items()},
        days=len(days),
        minimum_daily_count=min(days.values()),
        coverage_start=start.isoformat(),
        coverage_end=end.isoformat(),
    )
    return snapshot, report
