"""Exact, composable activity totals. No ticket identifiers or geometry in the cache."""

import json
import zlib
from collections import Counter
from datetime import date


class Activity:
    def __init__(self, end):
        self.end = end
        self.blocks = {}
        self.hits = {}
        self.sources = {}
        self.rows = 0
        self.methods = Counter()
        self.total = Counter()
        self.mapped = Counter()
        self.days = Counter()

    def add(self, key, day, hour, category, fine=None):
        stamp = day.toordinal() * 24 + hour
        hours = self.hits.setdefault(str(key), {})
        hours[stamp] = hours.get(stamp, 0) + 1
        slot = day.weekday() * 24 + hour
        bit = 1 << ((self.end - day).days // 7)
        block = self.blocks.setdefault(str(key), [{}, {}, 0.0, 0])
        masks, counts = block[:2]
        masks[slot] = masks.get(slot, 0) | bit
        counts[category] = counts.get(category, 0) + 1
        if fine is not None:
            block[2] += float(fine)
            block[3] += 1

    def apply(self, key, block, *, fines=True):
        self.sources[id(block)] = str(key)
        values = self.blocks.get(str(key))
        if values:
            masks, counts, amount, n = values
            block.update(
                tickets=sum(counts.values()),
                cats=Counter(counts).most_common(),
                slots=sorted(masks.items()),
            )
            if fines:
                block["fine"] = round(amount / n) if n else None

    def encode(self):
        return zlib.compress(
            json.dumps(
                vars(self) | {"end": self.end.isoformat()}, separators=(",", ":"), allow_nan=False
            ).encode(),
            level=1,
        )

    def include(self, encoded):
        data = json.loads(zlib.decompress(encoded))
        last = date.fromisoformat(data["end"])
        # A Monday ending a month and a Sunday ending a map can belong to
        # different reference weeks for each weekday. Shift each separately.
        shift = [((self.end - last).days + (last.weekday() - d) % 7) // 7 for d in range(7)]
        self.rows += data["rows"]
        for name in ("methods", "total", "mapped", "days"):
            getattr(self, name).update(data[name])
        for key, hours in data.get("hits", {}).items():
            dest = self.hits.setdefault(key, {})
            for stamp, n in hours.items():
                dest[int(stamp)] = dest.get(int(stamp), 0) + n
        for key, (slots, counts, amount, n) in data["blocks"].items():
            dest = self.blocks.setdefault(key, [{}, {}, 0.0, 0])
            for slot, mask in slots.items():
                slot = int(slot)
                dest[0][slot] = dest[0].get(slot, 0) | (mask << shift[slot // 24])
            for c, count in counts.items():
                c = int(c)
                dest[1][c] = dest[1].get(c, 0) + count
            dest[2] += amount
            dest[3] += n
