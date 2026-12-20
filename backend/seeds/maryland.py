"""Build Maryland street geometry with uv run backend/seeds/maryland.py /path/to/zips.

Use PLACE/tl_2026_24_place.zip and EDGES/tl_2026_{24003,24021,24027,24033}_edges.zip
from https://www2.census.gov/geo/tiger/TIGER2026/. Contains no ticket records.
"""

# /// script
# dependencies = ["pyshp==3.2.0", "shapely==2.2.0"]
# ///
import gzip
import json
import sys
from pathlib import Path

from colorado import streets

if __name__ == "__main__":
    municipal = set()
    for city, place, county in [
        ("annapolis", "2401600", "24003"),
        ("frederick", "2430325", "24021"),
        ("greenbelt", "2434775", "24033"),
        ("howard-county", None, "24027"),
        ("hyattsville", "2441250", "24033"),
        ("laurel", "2445900", "24033"),
        ("prince-georges-county", None, "24033"),
    ]:
        roads = streets(Path(sys.argv[1]), place, county)
        # Do not return the same street in both a town and its surrounding county.
        if city == "prince-georges-county":
            for road in roads:
                road["blocks"] = [b for b in road["blocks"] if b["segment"] not in municipal]
            roads = [road for road in roads if road["blocks"]]
        ids = [b["segment"] for street in roads for b in street["blocks"]]
        if not ids or len(set(ids)) != len(ids):
            raise ValueError(f"Missing or duplicate segments in {city}")
        if place and county == "24033":
            municipal.update(ids)
        data = json.dumps(roads, separators=(",", ":"), allow_nan=False).encode()
        target = Path(__file__).with_name(f"us-md-{city}.json.gz")
        target.write_bytes(gzip.compress(data, compresslevel=9, mtime=0))
        print(city, len(roads), len(ids))
