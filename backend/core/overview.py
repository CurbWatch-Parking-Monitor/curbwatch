"""City-scale activity paths. Only complete public city layers are shared."""

import gzip
import json
import zlib
from functools import lru_cache
from hashlib import sha256

from django.contrib.gis.db.models import Extent, GeometryField
from django.core.cache import cache
from django.db import connection
from django.db.models.functions import Cast
from redis.exceptions import RedisError
from rest_framework.renderers import JSONRenderer

from .activity import window_slots
from .models import Block, City

LEVELS = ("unrated", "low", "moderate", "high", "weekday")
# Redis also holds account and throttle data. Bound the large values to 16 MiB.
CACHE_SLOTS = 8
MAX_BYTES = 2 * 1024 * 1024


def _level(city, window):
    weeks = city.weeks
    weekday, first, count = window
    if weeks == 0:
        return "CASE WHEN tickets > 0 THEN 4 ELSE 0 END", []
    if weeks < 4:
        return "0::integer", []

    # OR before counting so a date with tickets in several hours votes once.
    # Snapshot masks have at most 52 bits, plus at most one overnight shift.
    masks = []
    params = []
    slots = window_slots(city.coverage_end.weekday(), *window)
    for key, shift in slots:
        masks.append("(coalesce((slots ->> %s)::bigint, 0) << %s)")
        params.extend((key, shift))
    days = f"bit_count((({' | '.join(masks)}) & %s)::bit(64))"
    # Prefer the same byte as the offline map. Legacy rows lack this column value.
    # First integer day counts at or above 25% and 60%, as in window_activity.
    params.extend(((1 << weeks) - 1, (weeks + 3) // 4, (3 * weeks + 4) // 5))
    return (
        f'CASE WHEN tickets = 0 THEN 0 WHEN length("windows")=4200 THEN (get_byte("windows", {(weekday * 24 + first) * 25 + count - 1}) >> 6)+1 ELSE width_bucket({days}, ARRAY[%s,%s]::bigint[]) + 1 END',
        params,
    )


@lru_cache(maxsize=32)
def _extent(code, revision):
    # Derive this from the published streets, never a person's viewport.
    blocks = Block.objects.filter(city_id=code, city__revision=revision)
    return blocks.aggregate(box=Extent(Cast("geometry", GeometryField(srid=4326))))["box"]


def _interior(bounds):
    # Geography edges curve between corners. At the overview limit of 0.6°
    # longitude the maximum latitude deviation is <0.0004°. Leave a generous
    # margin for that and PostGIS's single-precision bounding boxes.
    w, s, e, n = bounds
    if e - w > 0.002 and n - s > 0.002:
        return w + 0.001, s + 0.001, e - 0.001, n - 0.001


def _query(city, window, bounds):
    level, params = _level(city, window)
    where = "city_id = %s"
    params.append(city.pk)
    if bounds:
        # Keep the geography index. A street wholly inside is a sure hit.
        # Test crossing streets and all edge cases with the original predicate.
        box = "ST_MakeEnvelope(%s,%s,%s,%s,4326)"
        intersects = f"ST_Intersects(geometry, {box}::geography)"
        inside = _interior(bounds)
        if inside:
            where += f" AND geometry && {box}::geography"
            where += f" AND (geometry::geometry @ {box} OR {intersects})"
            params.extend((*bounds, *inside, *bounds))
        else:
            where += f" AND {intersects}"
            params.extend(bounds)

    # PostGIS SVG has downward-positive Y like the canvas. Return at most five
    # strings instead of sending each geometry and its JSON history to Python.
    with connection.cursor() as cursor:
        cursor.execute(
            f"""SELECT {level},
                       string_agg(ST_AsSVG(ST_Transform(geometry::geometry, 3857), 0, 0), '')
                  FROM core_block WHERE {where} GROUP BY 1""",
            params,
        )
        paths = dict.fromkeys(LEVELS, "")
        for index, lines in cursor:
            paths[LEVELS[index]] = lines
        return paths


def _shared(city, window, gzip_ok):
    # The weekday-only and insufficient-history maps don't vary by hour.
    identity = (city.pk, city.revision, window if city.weeks >= 4 else None)
    tag = sha256(repr(identity).encode()).hexdigest()
    index = f"overview:v2:index:{int(tag, 16) % 1024}"
    try:
        entry = cache.get(index)
        if not entry or entry[0] != tag:
            # A single request leaves only a short-lived fingerprint.
            cache.set(index, (tag, None), timeout=600)
            return None, None
        if entry[1]:
            # A slot can have been reused since the index was written.
            layer = cache.get(entry[1])
            if layer and layer[0] == tag:
                return (layer[1] if gzip_ok else json.loads(gzip.decompress(layer[1]))), None
        if cache.add(f"{index}:build", 1, timeout=10):
            return None, (index, tag)
    except (RedisError, gzip.BadGzipFile, EOFError, zlib.error, ValueError):
        pass
    return None, None


def _store(destination, paths):
    index, tag = destination
    # Cache the wire format. Browsers can reuse both the scoring and compression.
    data = gzip.compress(JSONRenderer().render(paths), compresslevel=1, mtime=0)
    if len(data) <= MAX_BYTES:
        try:
            # Rotate through a fixed pool so popular cities don't repeatedly
            # evict each other just because their hashes share the same slot.
            counter = "overview:v2:next"
            cache.add(counter, 0, timeout=None)
            key = f"overview:v2:layer:{cache.incr(counter) % CACHE_SLOTS}"
            cache.set(key, (tag, data), timeout=1800)
            cache.set(index, (tag, key), timeout=1800)
        except (RedisError, ValueError):
            pass
    return data


def layer(request, *, gzip_ok=False):
    """Return a path dictionary, or compressed JSON for clients that accept it."""
    bounds = tuple(request[k] for k in ("west", "south", "east", "north"))
    window = tuple(request[k] for k in ("day", "start", "count"))
    inside = _interior(bounds)
    while True:
        city = (
            City.objects.only("revision", "weeks", "coverage_end")
            .filter(pk=request["code"])
            .first()
        )
        if not city:
            return dict.fromkeys(LEVELS, "")
        extent = _extent(city.pk, city.revision) if inside else None
        whole = (
            extent
            and inside[0] <= extent[0]
            and inside[1] <= extent[1]
            and inside[2] >= extent[2]
            and inside[3] >= extent[3]
        )
        destination = None
        if whole:
            cached, destination = _shared(city, window, gzip_ok)
            if cached is not None:
                return cached
        result = _query(city, window, None if whole else bounds)
        # A publish atomically replaces both the revision and the streets.
        # Retry if it committed between reading the metadata and the blocks.
        if City.objects.filter(pk=city.pk, revision=city.revision).exists():
            if destination:
                data = _store(destination, result)
                if gzip_ok:
                    return data
            return result
