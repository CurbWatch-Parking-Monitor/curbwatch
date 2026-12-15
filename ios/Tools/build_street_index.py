"""Build identical public street tiles for the iOS bundle and static map host."""
import gzip
import hashlib
import json
import math
import os
import re
import sqlite3
import struct
import sys
import zlib
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LOCAL = "us-ny-syracuse"
REMOTE = {
    "us-co-denver": "denver.json.gz",
    "us-co-boulder": "boulder.json.gz",
    "us-co-colorado-springs": "colorado-springs.json.gz",
    "us-ny-new-york-city": "new-york-city.json.gz",
    "us-md-montgomery-county": "montgomery-county.json.gz",
    "us-dc-washington": "washington-dc.json.gz",
}
GRID = 32768  # about 3.7 km in the Northeast


def point(lon, lat):
    y = math.asinh(math.tan(math.radians(lat)))
    return round((lon + 180) / 360 * 2**28), round((1 - y / math.pi) * 2**27)


def union(boxes):
    return tuple(op(values) for op, values in zip((min, max, min, max), zip(*boxes)))


def record(code, street, block, categories):
    identity = (f"segment-id/{block['segment']}" if "segment" in block
                else f"{street.casefold()}/{block['block']}")
    key = hashlib.sha256(f"{code}/{identity}".encode()).digest()[:16]
    lines = bytearray()
    xs, ys = [], []
    for line in block["lines"]:
        lines.extend(struct.pack("<I", len(line) // 2))
        for lon, lat in zip(line[::2], line[1::2]):
            x, y = point(lon, lat)
            xs.append(x)
            ys.append(y)
            lines.extend(struct.pack("<ii", x, y))
    slots = b"".join(struct.pack("<BQ", slot, mask) for slot, mask in block.get("slots", []))
    info = json.dumps(dict(name=street, number=block["block"], start=block["from"], end=block["to"],
                           tickets=block.get("tickets", 0), fine=block.get("fine"),
                           categories=[categories[i] for i, _ in block.get("cats", [])],
                           **({"sweeping": block["sweeping"]} if "sweeping" in block else {}),
                           **({"weekdays": block["weekdays"]} if "weekdays" in block else {})),
                      separators=(",", ":")).encode()
    bounds = min(xs), max(xs), min(ys), max(ys)
    # Fixed-size header allows drawing to skip details and offscreen geometry.
    header = struct.pack("<7I16s", *bounds, len(lines), len(slots), len(info), key)
    return bounds, header + lines + slots + info


def make_tiles(code, path):
    with (gzip.open if path.suffix == ".gz" else open)(path, "rb") as f:
        city = json.load(f)
    streets = city.pop("streets")
    daily = city["version"] == 2 and city["weeks"] == 0
    colorado = code.startswith("us-co-") and city["version"] in (3, 4) and city["weeks"] == 0
    if not daily and not colorado and city["version"] != 1:
        raise ValueError("Unsupported street snapshot")
    if city["timeZone"] != ("America/Denver" if colorado else "America/New_York"):
        raise ValueError("Update the map clock before adding a new time zone")
    city["streets"] = []
    groups = defaultdict(list)
    for street in streets:
        name = street["name"]
        for block in street["blocks"]:
            weekdays = block.get("weekdays")
            if colorado and any(k in block for k in ("slots", "weekdays", "tickets", "fine", "cats")):
                raise ValueError("Colorado maps have no block ticket history")
            if daily:
                if (not isinstance(weekdays, list) or len(weekdays) != 7
                        or not all(type(n) is int and n >= 0 for n in weekdays)
                        or sum(weekdays) != block.get("tickets", 0) or "slots" in block):
                    raise ValueError("Invalid weekday counts")
            elif weekdays is not None:
                raise ValueError("Unexpected weekday counts in hourly snapshot")
            bounds, data = record(code, name, block, city["categories"])
            x0, x1, y0, y1 = bounds
            # Each block belongs to exactly one tile. Index actual bounds, including
            # any lines that cross a grid seam, to find it from either side.
            groups[(x0 + x1) // (2 * GRID), (y0 + y1) // (2 * GRID)].append((bounds, data, name))
    tiles = []
    for rows in groups.values():
        raw = b"".join(data for _, data, _ in rows)
        if len(raw) > 8 * 1024 * 1024:
            raise ValueError("Split this tile before publishing")
        digest = hashlib.sha256(raw).hexdigest()
        compressor = zlib.compressobj(level=6, wbits=-15)
        compressed = compressor.compress(raw) + compressor.flush()
        tiles.append((digest, union(b for b, _, _ in rows), len(raw), compressed, sorted({r[2] for r in rows})))
    return city, tiles


def revision(digests):
    return hashlib.sha256("".join(sorted(digests)).encode()).hexdigest()


def publish(seeds, folder):
    """Append immutable files. Keep prior revisions for installed apps."""
    folder.mkdir(parents=True, exist_ok=True)
    digests = []
    for code, name in REMOTE.items():
        _, tiles = make_tiles(code, seeds / name)
        for digest, _, _, payload, _ in tiles:
            target = folder / (digest + ".cwmap")
            if not target.exists() or target.read_bytes() != payload:
                tmp = target.with_suffix(".tmp")
                tmp.write_bytes(payload)
                tmp.replace(target)
            digests.append(digest)
    catalog = {"revision": revision(digests), "files": sorted(digests)}
    tmp = folder / "catalog.tmp"
    tmp.write_text(json.dumps(catalog))
    tmp.replace(folder / "catalog.json")


def build(output, hosted=""):
    output.parent.mkdir(exist_ok=True, parents=True)
    temporary = output.with_suffix(".building")
    temporary.unlink(missing_ok=True)
    db = sqlite3.connect(temporary)
    try:
        db.executescript("""
            PRAGMA journal_mode=OFF;
            CREATE TABLE cities(code TEXT PRIMARY KEY, snapshot TEXT);
            CREATE TABLE coverage(city TEXT PRIMARY KEY, x0 INTEGER, x1 INTEGER, y0 INTEGER, y1 INTEGER);
            CREATE TABLE directory(city TEXT, street TEXT, label TEXT, PRIMARY KEY(city, street)) WITHOUT ROWID;
            CREATE TABLE tile(id INTEGER PRIMARY KEY, city TEXT, digest TEXT, size INTEGER,
                              x0 INTEGER, x1 INTEGER, y0 INTEGER, y1 INTEGER, bundled INTEGER);
            CREATE TABLE payload(id INTEGER PRIMARY KEY, data BLOB);
            CREATE TABLE named(street TEXT, id INTEGER, PRIMARY KEY(street,id)) WITHOUT ROWID;
        """)
        packs = {code: make_tiles(code, ROOT / "backend/seeds" / name) for code, name in REMOTE.items()}
        remote = hosted == revision(t[0] for _, tiles in packs.values() for t in tiles)
        packs[LOCAL] = make_tiles(LOCAL, ROOT / "ios/CurbWatch/Resources/syracuse-risk.json")
        with db:
            for code, (city, tiles) in packs.items():
                bundled = not remote or code == LOCAL
                db.execute("INSERT INTO cities VALUES (?,?)", (code, json.dumps(city)))
                db.execute("INSERT INTO coverage VALUES (?,?,?,?,?)", (code, *union(t[1] for t in tiles)))
                for digest, bounds, size, data, names in tiles:
                    row = db.execute("INSERT INTO tile VALUES (NULL,?,?,?,?,?,?,?,?)",
                                     (code, digest, size, *bounds, bundled))
                    if bundled:
                        db.execute("INSERT INTO payload VALUES (?,?)", (row.lastrowid, data))
                    for name in names:
                        label = re.sub(r"\b(\d+)(?:ST|ND|RD|TH)\b", r"\1", name.upper())
                        label = " ".join(re.findall(r"[A-Z0-9]+", label))
                        db.execute("INSERT OR IGNORE INTO directory VALUES (?,?,?)", (code, name, label))
                        db.execute("INSERT INTO named VALUES (?,?)", (name, row.lastrowid))
        print("Street tiles:", "on demand" if remote else "bundled offline")
    finally:
        db.close()
    temporary.replace(output)


if __name__ == "__main__":
    if sys.argv[1] == "--publish":
        publish(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        build(Path(sys.argv[1]), os.getenv("CW_HOSTED_MAP_REVISION", ""))
