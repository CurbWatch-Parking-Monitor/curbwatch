"""Rebuild the offline regional overview from Natural Earth and city seeds.

Run from web/ with uv run scripts/region.py /path/to/zips.
Download the named archives from https://naturalearth.s3.amazonaws.com/
under 10m_physical (land, lakes, rivers) or 10m_cultural (other layers).
"""

# /// script
# dependencies = ["pyshp==3.2.0", "shapely==2.2.0"]
# ///
import gzip
import json
import math
import sys
from collections import defaultdict
from pathlib import Path

import shapefile
from shapely import get_parts, line_merge
from shapely.geometry import MultiLineString, box, shape

region = box(-126, 20, -55, 58)
detail = box(-81, 37, -70, 45).union(box(-106, 38, -104, 41))
paths = defaultdict(list)


def features(name):
    # Portrait overviews span well outside the US. Keep a coarse land outline
    # beyond the regional roads and labels so the map doesn't end in open water.
    extent = box(-180, -80, 180, 85) if name == "land" else region
    with shapefile.Reader(str(Path(sys.argv[1]) / f"ne_10m_{name}.zip")) as reader:
        for item in reader.iterShapeRecords(bbox=extent.bounds):
            if not item.shape.shapeType:
                continue
            geometry = shape(item.shape.__geo_interface__).intersection(extent)
            if not geometry.is_empty:
                yield item.record, geometry


def north(y):
    return math.degrees(math.asinh(math.tan(math.radians(y))))


def point(lon, lat, scale=1000):
    # Web Mercator relative to 76°W, 41°N.
    return f"{round((lon + 76) * scale)} {round((north(41) - north(lat)) * scale)}"


def add(layer, geom):
    if hasattr(geom, "geoms"):
        for part in geom.geoms:
            add(layer, part)
    elif geom.geom_type == "Polygon":
        if geom.area > 0.001:
            add(layer, geom.exterior)
            for hole in geom.interiors:
                add(layer, hole)
    elif geom.length > 0.005:
        tolerance = 0.003 if geom.intersects(detail) else 0.02
        if layer == "land" and not geom.intersects(region):
            if geom.length < 1:
                return
            tolerance = 0.15
        coords = geom.simplify(tolerance).coords
        paths[layer].append("M" + " ".join(point(x, y) for x, y in coords))


for source, layer in [
    ("land", "land"),
    ("lakes", "lake"),
    ("rivers_lake_centerlines", "river"),
    ("urban_areas", "urban"),
    ("admin_1_states_provinces_lines", "border"),
]:
    for _, geom in features(source):
        add(layer, geom)
for road, geom in features("roads"):
    if road.type in ("Major Highway", "Beltway", "Secondary Highway") and (
        road.scalerank <= 5 or geom.intersects(detail)
    ):
        add("highway" if road.scalerank <= 5 else "road", geom)

# Only draw longer streets for orientation. Omit names, activity and block metadata.
for city in ["washington-dc", "new-york-city", "buffalo", "denver", "boulder", "colorado-springs"]:
    with gzip.open(f"../backend/seeds/{city}.json.gz") as seed:
        for street in json.load(seed)["streets"]:
            lines = MultiLineString(
                [
                    list(zip(line[::2], line[1::2]))
                    for block in street["blocks"]
                    for line in block["lines"]
                ]
            )
            for part in get_parts(line_merge(lines)):
                if part.length >= 0.003:
                    coords = part.simplify(0.00015).coords
                    paths["street"].append(
                        "M" + " ".join(point(x, y, 10000) for x, y in coords)
                    )

towns = sorted(
    (
        (r.pop_max, r.name, round(p.x, 3), round(p.y, 3))
        for r, p in features("populated_places_simple")
        if r.name not in ("Syracuse", "Buffalo", "New York", "Washington,  D.C.", "Denver", "Boulder", "Colorado Springs")
    ),
    reverse=True,
)
data = {"paths": {k: "".join(v) for k, v in paths.items()}, "towns": towns}
Path("../backend/map_context/region.json").write_text(json.dumps(data, separators=(",", ":")) + "\n")
