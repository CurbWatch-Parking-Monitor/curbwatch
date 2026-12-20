"""Create catalog fixtures for the simulator test bundle only."""
import base64
import gzip
import hashlib
import json
import sys
from collections import defaultdict
from pathlib import Path


def generate(root, output):
    output.mkdir(parents=True, exist_ok=True)
    cities = []
    windows = base64.b64encode(bytes([255, 129] * 16 + [120, 129])).decode()
    # The Broadway lesson also needs a chart with a distinct peak every day.
    # Each day has 24 start hours, each with 25 possible durations. The pairs
    # encode run length, then activity. Noon has three days, other hours one.
    practice = base64.b64encode(bytes([150, 129, 150, 129, 25, 131, 150, 129, 125, 129] * 7)).decode()
    for code, seed in {
        "us-ny-syracuse": root / "ios/CurbWatch/Resources/syracuse-risk.json",
        "us-ny-new-york-city": root / "backend/seeds/new-york-city.json.gz",
        "us-dc-washington": root / "backend/seeds/washington-dc.json.gz",
        "us-md-montgomery-county": root / "backend/seeds/montgomery-county.json.gz",
        "us-co-denver": root / "backend/seeds/denver.json.gz",
        "us-co-colorado-springs": root / "backend/seeds/colorado-springs.json.gz",
        "us-co-boulder": root / "backend/seeds/boulder.json.gz",
        "us-ny-buffalo": root / "backend/seeds/buffalo.json.gz",
        "us-md-annapolis": root / "backend/seeds/us-md-annapolis.json.gz",
        "us-md-frederick": root / "backend/seeds/us-md-frederick.json.gz",
        "us-md-greenbelt": root / "backend/seeds/us-md-greenbelt.json.gz",
        "us-md-howard-county": root / "backend/seeds/us-md-howard-county.json.gz",
        "us-md-hyattsville": root / "backend/seeds/us-md-hyattsville.json.gz",
        "us-md-laurel": root / "backend/seeds/us-md-laurel.json.gz",
        "us-md-prince-georges-county": root / "backend/seeds/us-md-prince-georges-county.json.gz",
    }.items():
        with (gzip.open if seed.suffix == ".gz" else open)(seed, "rb") as source:
            header = json.load(source)
        if isinstance(header, list):
            # The Maryland seeds contain only geometry. Mirror install_ticket_agencies.
            header = dict(version=4, streets=header, categories=[], weeks=0,
                          city=code[6:].replace("-", " ").title() + ", MD",
                          coverageStart="2026-10-06", coverageEnd="2026-10-06",
                          timeZone="America/New_York", attribution="Census TIGER/Line")
        if code == "us-ny-syracuse":
            (output / seed.name).write_bytes(seed.read_bytes())
        groups = defaultdict(lambda: defaultdict(list))
        for street in header.pop("streets"):
            for block in street["blocks"]:
                name = street["name"]
                identity = (f"segment-id/{block['segment']}" if "segment" in block
                            else f"{name.casefold()}/{block['block']}")
                block["key"] = hashlib.sha256(f"{code}/{identity}".encode()).hexdigest()[:32]
                if header["weeks"] and block.get("tickets"):
                    # Known 1-day high-activity windows exercise map/dial parity.
                    block["windows"] = practice if name == "BROADWAY · Manhattan" else windows
                x, y = block["lines"][0][:2]
                groups[int(x * 100), int(y * 100)][name].append(block)
        files = []
        for rows in groups.values():
            flat = [line for blocks in rows.values() for b in blocks for line in b["lines"]]
            xs = [x for line in flat for x in line[::2]]
            ys = [y for line in flat for y in line[1::2]]
            data = json.dumps([dict(name=k, blocks=v) for k, v in rows.items()]).encode()
            digest = hashlib.sha256(data).hexdigest()
            (output / digest).write_bytes(data)
            files.append(dict(hash=digest, length=len(data), size=len(data), streets=list(rows),
                              bounds=[min(xs), min(ys), max(xs), max(ys)]))
        cities.append(dict(code=code, files=files, header=header, revision="fixture"))
    (output / "catalog.json").write_text(json.dumps(cities))


if __name__ == "__main__":
    generate(Path(__file__).resolve().parents[2], Path(sys.argv[1]))
