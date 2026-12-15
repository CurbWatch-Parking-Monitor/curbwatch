"""Build the iOS spatial index from the repo's public snapshots, without a network step."""
import gzip
import hashlib
import json
import math
import sqlite3
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = {
    "us-ny-syracuse": ROOT / "ios/CurbWatch/Resources/syracuse-risk.json",
    "us-ny-new-york-city": ROOT / "backend/seeds/new-york-city.json.gz",
    "us-md-montgomery-county": ROOT / "backend/seeds/montgomery-county.json.gz",
    "us-dc-washington": ROOT / "backend/seeds/washington-dc.json.gz",
}


def point(lon, lat):
    # MKMapPoint units. Rounding to an integer costs at most 8 cm.
    y = math.asinh(math.tan(math.radians(lat)))
    return round((lon + 180) / 360 * 2**28), round((1 - y / math.pi) * 2**27)


def index_city(db, code, path):
    with (gzip.open if path.suffix == ".gz" else open)(path, "rb") as f:
        city = json.load(f)
    streets = city.pop("streets")
    daily = city["version"] == 2 and city["weeks"] == 0
    if not daily and city["version"] != 1:
        raise ValueError("Unsupported street snapshot")
    if city["timeZone"] != "America/New_York":
        raise ValueError("Update the map clock before adding a new time zone")
    city["streets"] = []
    db.execute("INSERT INTO cities VALUES (?,?)", (code, json.dumps(city)))
    rows = []
    for street in streets:
        name = street["name"]
        for block in street["blocks"]:
            identity = (f"segment-id/{block['segment']}" if "segment" in block
                        else f"{name.casefold()}/{block['block']}")
            key = hashlib.sha256(f"{code}/{identity}".encode()).hexdigest()[:32]
            lines = block.pop("lines")
            coords = bytearray()
            xs, ys = [], []
            for line in lines:
                coords.extend(struct.pack("<I", len(line) // 2))
                for lon, lat in zip(line[::2], line[1::2]):
                    x, y = point(lon, lat)
                    xs.append(x)
                    ys.append(y)
                    coords.extend(struct.pack("<ii", x, y))
            weekdays = block.get("weekdays")
            if daily:
                if (not isinstance(weekdays, list) or len(weekdays) != 7
                        or not all(type(n) is int and n >= 0 for n in weekdays)
                        or sum(weekdays) != block.get("tickets", 0) or "slots" in block):
                    raise ValueError("Invalid weekday counts")
            elif weekdays is not None:
                raise ValueError("Unexpected weekday counts in hourly snapshot")
            masks = b"".join(struct.pack("<BQ", slot, mask) for slot, mask in block.pop("slots", []))
            details = (name, block["block"], block["from"], block["to"], block.get("tickets", 0),
                       block.get("fine"), json.dumps([city["categories"][i] for i, _ in block.get("cats", [])]),
                       json.dumps(weekdays) if daily else None)
            rows.append(((min(xs), max(xs), min(ys), max(ys)), key, coords, masks, details))
    # Neighbouring blocks share disk pages. Drawing never loads names, fines or categories.
    for bounds, key, coords, masks, details in sorted(rows):
        row = db.execute("INSERT INTO ink VALUES (NULL,?,?,?,?)", (code, key, coords, masks))
        db.execute("INSERT INTO extent VALUES (?,?,?,?,?)", (row.lastrowid, *bounds))
        db.execute("INSERT INTO details VALUES (?,?,?,?,?,?,?,?,?)", (row.lastrowid, *details))


def build(output):
    output.parent.mkdir(exist_ok=True, parents=True)
    temporary = output.with_suffix(".building")
    temporary.unlink(missing_ok=True)
    db = sqlite3.connect(temporary)
    try:
        db.executescript("""
            PRAGMA journal_mode=OFF;
            CREATE TABLE cities(code TEXT PRIMARY KEY, snapshot TEXT);
            CREATE TABLE ink(id INTEGER PRIMARY KEY, city TEXT, key TEXT, lines BLOB, slots BLOB);
            CREATE VIRTUAL TABLE extent USING rtree_i32(id, x0, x1, y0, y1);
            CREATE TABLE details(id INTEGER PRIMARY KEY, street TEXT, number INTEGER,
                                 first TEXT, last TEXT, tickets INTEGER, fine INTEGER, categories TEXT, weekdays TEXT);
        """)
        with db:
            for code, path in SOURCES.items():
                index_city(db, code, path)
    finally:
        db.close()
    temporary.replace(output)


if __name__ == "__main__":
    build(Path(sys.argv[1]))
