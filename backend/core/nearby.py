"""Small, single-city snapshots compatible with the offline iOS risk engine."""

import math

from django.contrib.gis.db.models.functions import Distance
from django.contrib.gis.geos import Point
from django.contrib.gis.measure import D
from django.db.models import Subquery
from drf_spectacular.utils import extend_schema
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from .atlas import packed
from .models import Block
from .public import Coordinates, MapAccess

LIMIT = 250


class NearbyRequest(Coordinates):
    radius_m = serializers.IntegerField(min_value=100, max_value=2000, default=1000)

    def validate(self, attrs):
        if not all(math.isfinite(x) for x in attrs.values()):
            raise serializers.ValidationError("Expected finite coordinates.")
        return attrs


class NearbyResult(serializers.Serializer):
    code = serializers.CharField(allow_null=True)
    revision = serializers.CharField(allow_null=True)
    truncated = serializers.BooleanField()
    snapshot = serializers.DictField(allow_null=True)


def map_blocks():
    return Block.objects.select_related("city").only(
        "key",
        "street",
        "number",
        "geometry",
        "tickets",
        "slots",
        "windows",
        "evidence",
        "map_details",
        "city__name",
        "city__timezone",
        "city__coverage_start",
        "city__coverage_end",
        "city__weeks",
        "city__revision",
        "city__summary",
    )


def local_blocks(latitude, longitude, radius_m):
    point = Point(longitude, latitude, srid=4326)
    candidates = (
        map_blocks()
        .filter(geometry__dwithin=(point, D(m=radius_m)))
        .annotate(distance=Distance("geometry", point))
        .order_by("distance", "key")
    )
    # Resolve city and fetch geometry in a single statement, across a single revision.
    closest = Subquery(candidates.values("city_id")[:1])
    return candidates.filter(city_id=closest)[: LIMIT + 1]


def encode_blocks(blocks):
    if not blocks:
        return dict(code=None, revision=None, snapshot=None, truncated=False)
    city = blocks[0].city
    streets_only = city.summary.get("granularity") == "streets"
    annual = city.summary.get("granularity") == "citywide"
    names = list(city.summary["categories"])
    by_street = {}
    for b in blocks:
        details = b.map_details
        entry = {
            "key": b.key,
            "block": b.number,
            "from": details["from"],
            "to": details["to"],
            "lines": [[c for pt in line.coords for c in pt] for line in b.geometry],
        }
        if annual:
            if "sweeping" in details:
                entry["sweeping"] = details["sweeping"]
        elif not streets_only:
            entry.update(
                tickets=b.tickets,
                fine=details["fine"],
                cats=[[names.index(name), count] for name, count in details["categories"]],
            )
            if city.weeks == 0:
                entry["weekdays"] = details["weekdays"]
            else:
                if b.windows:
                    entry["windows"] = packed(bytes(b.windows))
                from .map_delta import masks

                slots = masks(b.evidence["hours"], city.coverage_end) if b.evidence else b.slots
                entry["slots"] = sorted([int(slot), mask] for slot, mask in slots.items())
        by_street.setdefault(b.street, []).append(entry)
    streets = [
        {"name": street, "blocks": sorted(rows, key=lambda r: r["block"])}
        for street, rows in sorted(by_street.items())
    ]
    snapshot = dict(
        version=4 if streets_only else 3 if annual else 2 if city.weeks == 0 else 1,
        **({"citywide": city.summary["citywide"]} if annual else {}),
        city=city.name,
        timeZone=city.timezone,
        weeks=city.weeks,
        coverageStart=city.coverage_start.isoformat(),
        coverageEnd=city.coverage_end.isoformat(),
        attribution=city.summary["attribution"],
        categories=names,
        streets=streets,
    )
    return dict(code=city.code, revision=city.revision, snapshot=snapshot, truncated=False)


def encode_nearby(blocks):
    return encode_blocks(blocks[:LIMIT]) | {"truncated": len(blocks) > LIMIT}


class Nearby(MapAccess, APIView):
    @extend_schema(request=NearbyRequest, responses=NearbyResult)
    def post(self, request):
        form = NearbyRequest(data=request.data)
        form.is_valid(raise_exception=True)
        result = encode_nearby(list(local_blocks(**form.validated_data)))
        return Response(result, headers={"Cache-Control": "private, no-store"})
