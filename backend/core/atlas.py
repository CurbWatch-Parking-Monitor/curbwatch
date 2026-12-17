"""Private map releases. Immutable files, one atomic pointer per city."""

import base64
import gzip
import json
from collections import defaultdict
from datetime import timedelta
from functools import lru_cache
from hashlib import sha256
from itertools import batched

from django.conf import settings
from django.core.cache import cache
from django.db import connection, transaction
from django.http import Http404, HttpResponse, HttpResponseNotModified
from django.utils import timezone
from django.utils.http import parse_etags
from drf_spectacular.utils import extend_schema
from rest_framework.views import APIView

from .activity import MODEL, compile_windows
from .models import Block, City, MapFile


def wire(data):
    return json.dumps(data, separators=(",", ":"), allow_nan=False, sort_keys=True).encode()


def packed(raw):
    """Run pairs keep the in-memory client representation small on sparse blocks."""
    if not raw:
        return None
    result = bytearray()
    for byte in raw:
        if result and byte == result[-1] and result[-2] < 255:
            result[-2] += 1
        else:
            result.extend((1, byte))
    return base64.b64encode(result).decode()


def calculate(block, city):
    block.windows = compile_windows(block.slots, city.weeks, city.coverage_end.weekday())


def header(city):
    s = city.summary
    return dict(
        version={"streets": 4, "citywide": 3, "weekday": 2}.get(s.get("granularity"), 1),
        city=city.name,
        timeZone=city.timezone,
        weeks=city.weeks,
        coverageStart=str(city.coverage_start),
        coverageEnd=str(city.coverage_end),
        generatedAt=city.generated_at.isoformat(),
        attribution=s["attribution"],
        categories=sorted(s["categories"]),
        **({"insights": city.atlas["insights"]} if "insights" in city.atlas else {}),
        **({"citywide": s["citywide"]} if "citywide" in s else {}),
    )


def entry(block, names):
    d = block.map_details
    b = {
        "block": block.number,
        "key": block.key,
        "from": d["from"],
        "to": d["to"],
        "lines": [[v for pt in line.coords for v in pt] for line in block.geometry],
    }
    for k in ("weekdays", "sweeping"):
        if k in d:
            b[k] = d[k]
    if block.tickets:
        b.update(
            tickets=block.tickets,
            fine=d["fine"],
            cats=[[names.index(k), n] for k, n in d["categories"]],
        )
        if block.windows:
            b["windows"] = packed(bytes(block.windows))
        if block.evidence:
            volume = defaultdict(int)
            for stamp, n in block.evidence["hours"].items():
                volume[(int(stamp) - 24) % 168] += n
            b["volume"] = sorted(volume.items())
    return b


def save_file(data, pending):
    raw = wire(data)
    digest = sha256(raw).hexdigest()
    blob = gzip.compress(raw, compresslevel=4, mtime=0)
    pending.append(MapFile(digest=digest, payload=blob))
    return dict(hash=digest, size=len(blob), length=len(raw))


def update_insights(city, rows, streets=None):
    """Maintain the Syracuse search summary by replacing touched street contributions."""
    from .map_delta import masks

    table = city.atlas.setdefault("streetCounts", {}) if streets is not None else {}
    grid = (
        city.atlas.get("insights", {}).get("grid", [0] * 168) if streets is not None else [0] * 168
    )
    ranking = (
        city.atlas.get("insights", {}).get("ranking", [[] for _ in range(168)])
        if streets is not None
        else [[] for _ in range(168)]
    )
    dirty = set()
    if streets is not None:
        for name in streets:
            for slot, (_, count) in table.pop(name, {}).items():
                grid[int(slot)] -= count
                dirty.add(int(slot))
    combined = defaultdict(dict)
    for b in rows:
        slots = masks(b.evidence["hours"], city.coverage_end) if b.evidence else b.slots
        for raw, bits in slots.items():
            slot = int(raw)
            union, total = combined[b.street].get(slot, (0, 0))
            combined[b.street][slot] = (union | bits, total + bits.bit_count())
    for name, values in combined.items():
        table[name] = {}
        for slot, (union, total) in values.items():
            table[name][str(slot)] = [union.bit_count(), total]
            grid[slot] += total
            dirty.add(slot)
    for slot in dirty:
        key = str(slot)
        order = sorted(((-entry[key][0], name) for name, entry in table.items() if key in entry))
        ranking[slot] = [dict(name=name, n=-days) for days, name in order[:5]]
    city.atlas["streetCounts"] = table
    city.atlas["insights"] = dict(grid=grid, ranking=ranking, categories=city.summary["categories"])


def publish_files(
    city,
    blocks,
    *,
    recalculated,
    chunks=None,
    partial=False,
    streets_changed=None,
    deleting=None,
    replaced_groups=(),
):
    """On a delta the caller supplies only the rows in changed groups."""
    groups = defaultdict(list)
    names = sorted(city.summary["categories"])
    files = dict(city.atlas.get("files", {})) if partial else {}
    for key in replaced_groups:
        files.pop(key, None)
    for block in blocks:
        groups[block.group].append(block)
    pending = []
    for key, rows in groups.items() if chunks is None else chunks:
        streets = defaultdict(list)
        for b in sorted(rows, key=lambda b: (b.street, b.number, b.key)):
            streets[b.street].append(entry(b, names))
        data = [dict(name=k, blocks=v) for k, v in streets.items()]
        bounds = list(zip(*(b.geometry.extent for b in rows), strict=True))
        info = save_file(data, pending)
        files[key] = info | dict(
            bounds=[min(bounds[0]), min(bounds[1]), max(bounds[2]), max(bounds[3])],
            streets=list(streets),
        )
        if len(pending) >= 32:
            MapFile.objects.bulk_create(pending, ignore_conflicts=True)
            pending.clear()
    MapFile.objects.bulk_create(pending, ignore_conflicts=True)
    previous = city.atlas.get("files", {})
    retain = city.atlas.get("previous", [])
    if previous and previous != files:
        retain = [v["hash"] for v in previous.values()]
    city.atlas = (city.atlas if partial else {}) | dict(model=MODEL, files=files, previous=retain)
    if city.pk == "us-ny-syracuse":
        if partial:
            rows = (
                Block.objects.filter(city=city)
                .exclude(pk=deleting)
                .only("street", "slots", "evidence")
            )
            if streets_changed is not None:
                rows = rows.filter(street__in=streets_changed)
            update_insights(city, rows, streets_changed)
        else:
            update_insights(
                city,
                blocks
                if chunks is None
                else Block.objects.filter(city=city).only("street", "slots", "evidence").iterator(),
            )
    # A changed file can contain only corrected metadata or deleted blocks.
    fields = ["atlas"]
    if recalculated:
        city.recomputed_at = timezone.now()
        fields.append("recomputed_at")
    city.save(update_fields=fields)


def initialize(city, blocks):
    # Spatial ordering on the initial build only. Delta publications retain group IDs.
    for i, b in enumerate(
        sorted(blocks, key=lambda b: (*[int(x * 100) for x in b.geometry.extent[:2]], b.key))
    ):
        b.group = str(i // 192)
        calculate(b, city)
    publish_files(city, blocks, recalculated=True)


def rebuild_blocks(city):
    """Caller holds the city row lock. Publish only after all groups succeed."""
    from .map_delta import masks

    baseline = city.atlas.get("baseline")
    count = 0

    def chunks():
        nonlocal count
        # Stream in the same spatial order as initialize. Avoid constructing
        # 100k geometry objects and Django bulk_update expressions at once.
        from django.db.models.expressions import RawSQL

        rows = Block.objects.filter(city=city).order_by(
            RawSQL("trunc(ST_XMin(geometry::geometry) * 100)", []),
            RawSQL("trunc(ST_YMin(geometry::geometry) * 100)", []),
            "key",
        )
        for index, group in enumerate(batched(rows.iterator(chunk_size=960), 192, strict=False)):
            for block in group:
                if block.evidence:
                    block.slots = masks(block.evidence["hours"], city.coverage_end)
                calculate(block, city)
            with connection.cursor() as cursor:
                cursor.execute(
                    """UPDATE core_block AS b SET "group"=%s, "windows"=v.data
                    FROM unnest(%s::bigint[], %s::bytea[]) AS v(id,data)
                    WHERE b.id=v.id AND b.city_id=%s""",
                    [str(index), [b.pk for b in group], [b.windows for b in group], city.pk],
                )
            count += len(group)
            yield str(index), group

    publish_files(city, (), chunks=chunks(), recalculated=True)
    if not count or count != city.summary["blocks"]:
        raise ValueError("Block count differs from the published city")
    if baseline is not None:
        city.atlas["baseline"] = baseline
    city.generated_at = timezone.now()
    city.revision = sha256(
        wire(
            [
                MODEL,
                city.revision,
                city.generated_at.isoformat(),
                [f["hash"] for f in city.atlas["files"].values()],
            ]
        )
    ).hexdigest()
    city.save(update_fields=["atlas", "revision", "generated_at"])
    return count


@transaction.atomic
def prune():
    referenced = set()
    for atlas in City.objects.select_for_update().order_by("code").values_list("atlas", flat=True):
        referenced.update(atlas.get("previous", []))
        referenced.update(f["hash"] for f in atlas.get("files", {}).values())
    expired = MapFile.objects.filter(created__lt=timezone.now() - timedelta(days=7))
    expired.exclude(pk__in=referenced).delete()


LAYERS = ("region", "syracuse-context", "bethesda-context")


@lru_cache(maxsize=3)
def layer(name):
    if name not in LAYERS:
        raise Http404
    path = settings.BASE_DIR / "map_context" / (name + ".json")
    if not path.is_file():
        raise Http404
    raw = path.read_bytes()
    return raw, dict(hash=sha256(raw).hexdigest(), size=len(raw))


@lru_cache(maxsize=1)
def legacy_keys():
    # Pre-download iOS timers used positions in the last shipped seed.
    from .snapshots import block_key

    seed = settings.BASE_DIR / "seeds" / "syracuse.json"
    if not seed.is_file():
        return []
    streets = json.loads(seed.read_bytes())["streets"]
    return [block_key("us-ny-syracuse", s["name"], b) for s in streets for b in s["blocks"]]


class Catalog(APIView):
    throttle_scope = "private"

    @extend_schema(responses={200: dict, 304: None})
    def get(self, request):
        # Authenticate in DRF before consulting shared storage or validators.
        browser = getattr(self, "browser", False)
        context = {name: layer(name)[1] for name in LAYERS} if browser else {}
        versions = list(
            City.objects.order_by("code").values_list("code", "revision", "generated_at")
        )
        signature = sha256(repr((MODEL, browser, context, versions)).encode()).hexdigest()
        tag = f'"{signature}"'
        if tag in parse_etags(request.headers.get("If-None-Match", "")):
            return HttpResponseNotModified(headers={"ETag": tag})
        zipped = "gzip" in request.headers.get("Accept-Encoding", "")
        headers = {"ETag": tag, "Vary": "Accept-Encoding"}
        if zipped:
            headers["Content-Encoding"] = "gzip"
        key = "maps:v1:" + signature
        try:
            blob = cache.get(key)
        except Exception:
            blob = None
        if blob:
            return HttpResponse(
                blob if zipped else gzip.decompress(blob),
                content_type="application/json",
                headers=headers,
            )
        cities = []
        for city in City.objects.defer("snapshot", "archive_state").order_by("code"):
            if city.atlas.get("model") == MODEL:
                cities.append(
                    dict(
                        code=city.pk,
                        revision=city.revision,
                        header=header(city)
                        | (
                            {"legacyKeys": legacy_keys()}
                            if not browser and city.pk == "us-ny-syracuse"
                            else {}
                        ),
                        files=list(city.atlas["files"].values()),
                    )
                )
        raw = wire(dict(version=1, model=MODEL, cities=cities, context=context))
        blob = gzip.compress(raw, compresslevel=4, mtime=0)
        try:
            cache.set(key, blob, timeout=600)
        except Exception:
            pass
        return HttpResponse(
            blob if zipped else raw, content_type="application/json", headers=headers
        )


class File(APIView):
    throttle_scope = "map_download"

    @extend_schema(responses={200: bytes})
    def get(self, request, digest):
        try:
            file = MapFile.objects.only("payload").get(pk=digest)
        except MapFile.DoesNotExist as exc:
            raise Http404 from exc
        return HttpResponse(
            bytes(file.payload),
            content_type="application/json",
            headers={"Content-Encoding": "gzip", "ETag": f'"{digest}"'},
        )


class Context(APIView):
    throttle_scope = "private"

    @extend_schema(responses={200: dict})
    def get(self, request, name):
        raw, info = layer(name)
        return HttpResponse(
            raw, content_type="application/json", headers={"ETag": '"' + info["hash"] + '"'}
        )


def legacy(city):
    if city.snapshot:
        return bytes(city.snapshot)
    from .map_delta import masks

    meta = header(city)
    meta.pop("insights", None)
    streets = defaultdict(list)
    for block in Block.objects.filter(city=city).order_by("street", "number", "key").iterator():
        row = entry(block, meta["categories"])
        row.pop("windows", None)
        row.pop("volume", None)
        row.pop("key")
        if block.map_details.get("segment") is not None:
            row["segment"] = block.map_details["segment"]
        if block.tickets:
            slots = (
                masks(block.evidence["hours"], city.coverage_end) if block.evidence else block.slots
            )
            row["slots"] = sorted((int(k), v) for k, v in slots.items())
        streets[block.street].append(row)
    return wire(meta | {"streets": [dict(name=k, blocks=v) for k, v in streets.items()]})
