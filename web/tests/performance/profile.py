"""Read-only map benchmark. Pipe through manage.py shell on a disposable NYC seed."""

import gzip
import json
import math
import os
from collections import defaultdict
from statistics import median
from time import perf_counter, process_time
from types import SimpleNamespace
from unittest.mock import patch

from core import overview, web
from core.activity import window_activity
from core.models import Block
from django.contrib.gis.db.models import GeometryField
from django.contrib.gis.db.models.functions import AsSVG, PointOnSurface, Transform
from django.db.models import FloatField, Func
from django.db.models.functions import Cast, Floor
from rest_framework.renderers import JSONRenderer

NYC = "us-ny-new-york-city"
RUNS = int(os.getenv("RUNS", "3"))
# The desktop center corresponds to the Manhattan/Queens view after a pan.
windows = [
    ("desktop", 2016, 1090, 1.25, -73.941, 40.736),
    ("phone", 390, 844, 2, -73.871, 40.761),
]
renderer = JSONRenderer()


def request_box(width, height, lon, lat, zoom):
    scale = 512 * 2**zoom / 360
    dx, dy = (width / 2 + 96) / scale, (height / 2 + 96) / scale
    y = math.asinh(math.tan(math.radians(lat)))

    def latitude(offset):
        return math.degrees(math.atan(math.sinh(y + math.radians(offset))))

    return {
        "code": NYC,
        "day": 1,
        "start": 10,
        "count": 2,
        "west": max(-74.27, math.floor((lon - dx) * 1000) / 1000),
        "east": min(-73.69, math.ceil((lon + dx) * 1000) / 1000),
        "south": max(40.48, math.floor(latitude(-dy) * 1000) / 1000),
        "north": min(40.93, math.ceil(latitude(dy) * 1000) / 1000),
    }


def grid(rows, box):
    # Each NYC block votes once, using a point on its line. Keep the class mix.
    cells = defaultdict(lambda: [0, 0, 0, 0])
    classes = {"low": 1, "moderate": 2, "high": 3}
    for x, y, tickets, slots, weeks, end in rows.iterator():
        index = 0
        if tickets and weeks >= 4:
            index = classes[
                window_activity(
                    slots, weeks, end.weekday(), box["day"], box["start"], box["count"]
                )[2]
            ]
        cells[(int(x), int(y))][index] += 1
    return [[x, y, *counts] for (x, y), counts in cells.items()]


def measure(width, height, lon, lat, zoom):
    box = request_box(width, height, lon, lat, zoom)
    request = SimpleNamespace(data=box, headers={})
    blocks = web.OverviewRequest(data=box).blocks(Block.objects)
    projected = Transform(Cast("geometry", GeometryField(srid=4326)), 3857)
    fields = ["tickets", "slots", "city__weeks", "city__coverage_end"]
    vector = blocks.values_list(AsSVG(projected, precision=0), *fields)
    # 16 logical pixels per cell at the lower whole zoom.
    step = 2 * math.pi * 6378137 * 16 / (512 * 2 ** math.floor(zoom))

    def axis(name):
        coordinate = Func(
            PointOnSurface(projected), function=name, output_field=FloatField()
        )
        return Floor(coordinate / step)

    grouped = blocks.values_list(axis("ST_X"), axis("ST_Y"), *fields)

    def streets():
        return web.Overview().post(request).data

    def python_streets(score=True):
        paths = {level: [] for level in overview.LEVELS}
        for line, tickets, slots, weeks, end in vector.iterator():
            level = "unrated"
            if tickets and weeks >= 4:
                level = "low"
                if score:
                    level = window_activity(
                        slots,
                        weeks,
                        end.weekday(),
                        box["day"],
                        box["start"],
                        box["count"],
                    )[2]
            paths[level].append(line)
        return {level: "".join(lines) for level, lines in paths.items()}

    methods = {
        "streets": streets,
        "python": python_streets,
        "noScore": lambda: python_streets(False),
        "grid": lambda: grid(grouped, box),
    }
    timings = {name: [] for name in methods}
    payloads = {}
    # Warm caches, then rotate order to avoid always running one variant first.
    for i in range(RUNS + 1):
        order = list(methods)
        shift = i % len(order)
        for name in order[shift:] + order[:shift]:
            start = perf_counter()
            cpu = process_time()
            raw = renderer.render(methods[name]())
            if i:
                timings[name].append(
                    [
                        round(1000 * (perf_counter() - start), 1),
                        round(1000 * (process_time() - cpu), 1),
                    ]
                )
            if name != "noScore":
                payloads[name] = raw

    def sql_ms(qs):
        return round(
            median(
                json.loads(qs.explain(analyze=True, format="json"))[0]["Execution Time"]
                for _ in range(RUNS)
            ),
            1,
        )

    cells = json.loads(payloads["grid"])
    paths = json.loads(payloads["streets"])
    # Parallel aggregation can reorder independent strokes of the same color.
    for level, old in json.loads(payloads["python"]).items():
        assert sorted(paths[level].split("M")) == sorted(old.split("M"))
    del payloads["python"]
    counts = [sum(col) for col in zip(*(c[2:] for c in cells), strict=True)]
    # A block can contain several disjoint paths. Count rows, not SVG moves.
    assert counts and sum(counts) == blocks.count()
    return {
        "bounds": box,
        "blocks": sum(counts),
        "counts": counts,
        "lines": sum(path.count("M") for path in paths.values()),
        "gridCells": len(cells),
        "timings": timings,
        "sqlMs": {"python": sql_ms(vector), "grid": sql_ms(grouped)},
        "gzipBytes": {
            k: len(gzip.compress(v, compresslevel=1)) for k, v in payloads.items()
        },
        "step": step,
        "streets": paths,
        "grid": cells,
    }


def run():
    for name, width, height, dpr, lon, lat in windows:
        for zoom in (12.25, 10.25):
            data = measure(width, height, lon, lat, zoom)
            print(
                json.dumps(
                    dict(
                        name=name,
                        width=width,
                        height=height,
                        dpr=dpr,
                        center=[lon, lat],
                        zoom=zoom,
                        **data,
                    ),
                    separators=(",", ":"),
                ),
                flush=True,
            )


# Measure the database path even if Redis already has the complete city.
with patch.object(overview, "_shared", return_value=(None, None)):
    run()
