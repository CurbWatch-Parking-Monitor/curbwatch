"""Replay the hourly bands on earlier weeks of local seeds. No database writes."""

import gzip
import json
import random
from datetime import date
from pathlib import Path

from core.activity import LEVELS, compile_windows

ROOT = Path(__file__).resolve().parent
SEEDS = [
    ROOT.parent / "ios/CurbWatch/Resources/syracuse-risk.json",
    ROOT / "seeds/washington-dc.json.gz",
    ROOT / "seeds/new-york-city.json.gz",
]


def evaluate(city, holdout, sample_size=2000):
    """Use older dates for scoring and measure subsequent block-hour frequency."""
    history = city["weeks"] - holdout
    if history < 12:
        raise ValueError("Not enough weeks to test pooled hourly activity")
    eligible = [
        block["slots"]
        for street in city["streets"]
        for block in street["blocks"]
        if block.get("slots")
    ]
    sample = random.Random(0).sample(eligible, min(sample_size, len(eligible)))
    hits = [0, 0, 0]
    dates = [0, 0, 0]
    end = date.fromisoformat(city["coverageEnd"]).weekday()
    for slots in sample:
        train = {i: bits >> holdout for i, bits in slots if bits >> holdout}
        if not train:
            continue
        values = compile_windows(train, history, end)
        for value in values[::25]:
            dates[value >> 6] += holdout
        for i, bits in slots:
            hits[values[i * 25] >> 6] += (bits & ((1 << holdout) - 1)).bit_count()
    return dict(zip(LEVELS, zip(hits, dates, strict=True), strict=True))


if __name__ == "__main__":
    for path in SEEDS:
        with gzip.open(path) if path.suffix == ".gz" else path.open("rb") as stream:
            snapshot = json.load(stream)
        for weeks in (8, 12):
            print(snapshot["city"], weeks, "weeks held out")
            for level, (tickets, total) in evaluate(snapshot, weeks).items():
                rate = f"{tickets / total:.2%}" if total else "insufficient data"
                print(f"  {level:9s} {rate} ({tickets}/{total})")
