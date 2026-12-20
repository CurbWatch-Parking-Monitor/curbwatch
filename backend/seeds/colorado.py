"""Build the two street maps with uv run backend/seeds/colorado.py /path/to/zips.

Use PLACE/tl_2026_08_place.zip and EDGES/tl_2026_{08013,08041}_edges.zip
from https://www2.census.gov/geo/tiger/TIGER2026/. No vehicle or ticket data.
"""

# /// script
# dependencies = ["pyshp==3.2.0", "shapely==2.2.0"]
# ///
import gzip
import json
import sys
from collections import defaultdict
from pathlib import Path

import shapefile
from shapely import get_parts, prepare
from shapely.geometry import shape


def streets(root, geoid, county):
    boundary = None
    if geoid:
        with shapefile.Reader(str(root / f"tl_2026_{geoid[:2]}_place.zip")) as places:
            boundary = next(
                shape(item.shape.__geo_interface__)
                for item in places.iterShapeRecords()
                if item.record.GEOID == geoid
            )
        prepare(boundary)
    roads = defaultdict(list)
    with shapefile.Reader(str(root / f"tl_2026_{county}_edges.zip")) as edges:
        for item in edges.iterShapeRecords(bbox=boundary.bounds if boundary is not None else None):
            r = item.record
            if r.MTFCC not in {"S1200", "S1400"} or not r.FULLNAME:
                continue
            numbers = [
                int(n) for n in (r.LFROMADD, r.LTOADD, r.RFROMADD, r.RTOADD) if n and n.isdecimal()
            ]
            if not numbers:
                continue
            road = shape(item.shape.__geo_interface__)
            if boundary is not None and not boundary.intersects(road):
                continue
            if boundary is not None and not boundary.covers(road):
                road = road.intersection(boundary)
            lines = []
            for part in get_parts(road):
                if part.geom_type == "LineString" and part.length > 0.000001:
                    lines.append([round(v, 6) for pt in part.coords for v in pt])
            if lines:
                roads[r.FULLNAME].append(
                    {
                        "segment": int(r.TLID),
                        "block": min(numbers) // 100 * 100,
                        "from": str(min(numbers)),
                        "to": str(max(numbers)),
                        "lines": lines,
                    }
                )
    return [
        {"name": name, "blocks": sorted(rows, key=lambda b: (b["block"], b["segment"]))}
        for name, rows in sorted(roads.items())
    ]


if __name__ == "__main__":
    for city, place, county in [
        ("Boulder", "0807850", "08013"),
        ("Colorado Springs", "0816000", "08041"),
    ]:
        snapshot = dict(
            version=4,
            city=f"{city}, CO",
            timeZone="America/Denver",
            weeks=0,
            coverageStart="2026-10-06",
            coverageEnd="2026-10-06",
            generatedAt="2026-10-06T00:00:00Z",
            attribution="U.S. Census Bureau · 2026 TIGER/Line streets and places",
            categories=[],
            streets=streets(Path(sys.argv[1]), place, county),
        )
        raw = json.dumps(snapshot, separators=(",", ":"), allow_nan=False).encode()
        target = Path(__file__).with_name(city.lower().replace(" ", "-") + ".json.gz")
        target.write_bytes(gzip.compress(raw, compresslevel=9, mtime=0))
        print(city, len(snapshot["streets"]), sum(len(s["blocks"]) for s in snapshot["streets"]))
