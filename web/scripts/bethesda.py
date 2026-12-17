"""Rebuild the web map's Bethesda street context with python3 web/scripts/bethesda.py."""

import itertools
import json
import math
import runpy
from pathlib import Path

WEB = Path(__file__).resolve().parents[1]
ORIGIN = -77.1, 39
# The county's centerline export also contains railways, waterways and trails.
ROAD_TYPES = {
    "RD",
    "DR",
    "AVE",
    "LN",
    "ST",
    "BLVD",
    "HWY",
    "CT",
    "RAMP",
    "PKWY",
    "PL",
    "TER",
    "WAY",
    "PIKE",
    "ALY",
    "CIR",
    "DRW",
    "ENT",
    "EXIT",
    "OVLK",
    "BYP",
    "PLZ",
    "CTR",
    "CRES",
}


def north(lat):
    return math.degrees(math.asinh(math.tan(math.radians(lat))))


def project(lon, lat):
    # Local Mercator origin keeps sub-meter precision in the canvas path.
    return round((lon - ORIGIN[0]) * 1e6), round((north(ORIGIN[1]) - north(lat)) * 1e6)


def context(rows):
    paths, labels, coords = [], [], []
    for road in rows:
        name = road.get("istreet", "")
        kind = name.rpartition(" ")[2]
        if kind not in ROAD_TYPES:
            continue
        for line in road["the_geom"]["coordinates"]:
            coords.extend(line)
            points = [project(*p) for p in line]
            paths.append("M" + " ".join(f"{x} {y}" for x, y in points))
            if kind in {"RAMP", "ENT", "EXIT"} or (
                kind == "HWY" and any(c.isdigit() for c in name)
            ):
                continue
            # Anchor labels on straight segments, never across a bend.
            a, b = max(itertools.pairwise(points), key=lambda pair: math.dist(*pair))
            length = round(math.dist(a, b))
            if length >= 300:
                (x, y), (u, v) = sorted((a, b))
                angle = round(math.atan2(v - y, u - x), 3)
                labels.append([name.title(), (x + u) // 2, (y + v) // 2, angle, length])
    labels.sort(key=lambda label: -label[-1])
    xs, ys = zip(*coords)
    bounds = {"west": min(xs), "east": max(xs), "south": min(ys), "north": max(ys)}
    return {
        "origin": ORIGIN,
        "bounds": bounds,
        "path": "".join(paths),
        "labels": labels,
    }


if __name__ == "__main__":
    source = runpy.run_path(WEB.parent / "backend/core/providers/montgomery_source.py")
    rows, _ = source["roads"]()
    output = WEB / "../backend/map_context/bethesda-context.json"
    output.write_text(json.dumps(context(rows), separators=(",", ":")) + "\n")
