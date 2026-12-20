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
    for code, seed in {
        "us-ny-syracuse": root / "ios/CurbWatch/Resources/syracuse-risk.json",
        "us-ny-new-york-city": root / "backend/seeds/new-york-city.json.gz",
        "us-dc-washington": root / "backend/seeds/washington-dc.json.gz",
        "us-md-montgomery-county": root / "backend/seeds/montgomery-county.json.gz",
        "us-co-denver": root / "backend/seeds/denver.json.gz",
        "us-co-colorado-springs": root / "backend/seeds/colorado-springs.json.gz",
        "us-co-boulder": root / "backend/seeds/boulder.json.gz",
        "us-ny-buffalo": root / "backend/seeds/buffalo.json.gz",
    }.items():
        with (gzip.open if seed.suffix == ".gz" else open)(seed, "rb") as source:
            header = json.load(source)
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
                    block["windows"] = windows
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
