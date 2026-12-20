from django.contrib.gis.db.models.functions import Distance
from django.contrib.gis.geos import Point
from django.contrib.gis.measure import D
from django.http import HttpResponse, HttpResponseNotModified
from django.shortcuts import get_object_or_404
from django.utils import timezone
from django.utils.http import parse_etags
from drf_spectacular.types import OpenApiTypes
from drf_spectacular.utils import extend_schema
from rest_framework import generics, serializers
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from .activity import activity
from .atlas import legacy
from .leaderboards import weekly_streets
from .models import Block, City
from .providers import CHECKERS


class CityInfo(serializers.ModelSerializer):
    ticket_checks = serializers.SerializerMethodField()

    def get_ticket_checks(self, obj) -> bool:
        return obj.pk in CHECKERS

    class Meta:
        model = City
        fields = [
            "code",
            "name",
            "state",
            "timezone",
            "revision",
            "generated_at",
            "weeks",
            "coverage_start",
            "coverage_end",
            "summary",
            "ticket_checks",
        ]


class MapAccess:
    permission_classes = [IsAuthenticated]
    throttle_scope = "public"


class Cities(MapAccess, generics.ListAPIView):
    serializer_class = CityInfo
    queryset = City.objects.defer("snapshot", "atlas", "archive_state").order_by("code")


class RankedStreet(serializers.Serializer):
    street = serializers.CharField()
    tickets = serializers.IntegerField(min_value=0)
    tied_streets = serializers.IntegerField(min_value=1)


class WeeklyStreetFact(serializers.Serializer):
    kind = serializers.CharField()
    tickets = serializers.IntegerField(min_value=1)
    street = serializers.CharField()
    street_tickets = serializers.IntegerField(min_value=1)


class CityStreetWeek(serializers.Serializer):
    code = serializers.CharField()
    name = serializers.CharField()
    starts_on = serializers.DateField(allow_null=True)
    ends_on = serializers.DateField(allow_null=True)
    most = RankedStreet(many=True)
    fewest = RankedStreet(many=True)
    facts = WeeklyStreetFact(many=True)


class WeeklyStreets(MapAccess, APIView):
    @extend_schema(responses=CityStreetWeek(many=True))
    def get(self, request):
        """Latest seven published days per city. Only public street counts are included."""
        data = CityStreetWeek(weekly_streets(), many=True).data
        return Response(data, headers={"Cache-Control": "private, no-store"})


class Snapshot(MapAccess, APIView):
    @extend_schema(responses={200: OpenApiTypes.OBJECT, 304: None})
    def get(self, request, code):
        city = get_object_or_404(
            City.objects.defer("archive_state"), pk=code, coverage_end__isnull=False
        )
        tag = f'"{city.revision}"'
        if tag in parse_etags(request.headers.get("If-None-Match", "")):
            return HttpResponseNotModified(headers={"ETag": tag})
        return HttpResponse(
            legacy(city),
            content_type="application/json",
            headers={"ETag": tag, "Cache-Control": "private, no-store"},
        )


class Coordinates(serializers.Serializer):
    latitude = serializers.FloatField(min_value=-90, max_value=90)
    longitude = serializers.FloatField(min_value=-180, max_value=180)


class BlockInfo(serializers.ModelSerializer):
    meters = serializers.SerializerMethodField()
    revision = serializers.CharField(source="city.revision")

    def get_meters(self, obj) -> float:
        return round(obj.distance.m, 1)

    class Meta:
        model = Block
        fields = ["key", "number", "street", "meters", "tickets", "revision"]


class BlockSearch(serializers.Serializer):
    street = serializers.CharField(max_length=180, required=False)


class BlockListItem(serializers.ModelSerializer):
    revision = serializers.CharField(source="city.revision")

    class Meta:
        model = Block
        fields = ["key", "street", "number", "tickets", "revision"]


class Blocks(MapAccess, generics.ListAPIView):
    serializer_class = BlockListItem

    @extend_schema(parameters=[BlockSearch])
    def get(self, request, **kwargs):
        return super().get(request, **kwargs)

    def get_queryset(self):
        form = BlockSearch(data=self.request.query_params)
        form.is_valid(raise_exception=True)
        return (
            Block.objects.filter(
                city_id=self.kwargs["code"], street__icontains=form.validated_data.get("street", "")
            )
            .select_related("city")
            .only("key", "number", "tickets", "street", "city__revision")
            .order_by("street", "number", "key")
        )


class Nearest(MapAccess, APIView):
    # Keep precise coordinates out of proxy query-string logs.
    @extend_schema(request=Coordinates, responses=BlockInfo)
    def post(self, request, code):
        form = Coordinates(data=request.data)
        form.is_valid(raise_exception=True)
        point = Point(form.validated_data["longitude"], form.validated_data["latitude"], srid=4326)
        match = (
            Block.objects.select_related("city")
            .defer("city__snapshot")
            .filter(city_id=code, geometry__dwithin=(point, D(m=150)))
            .annotate(distance=Distance("geometry", point))
            .order_by("distance", "key")
            .first()
        )
        if not match:
            return Response({"detail": "No mapped block within 150 meters."}, status=404)
        return Response(BlockInfo(match).data, headers={"Cache-Control": "no-store"})


class Timestamp(serializers.DateTimeField):
    def enforce_timezone(self, value):
        if timezone.is_naive(value):
            raise serializers.ValidationError("Use an ISO timestamp with UTC offset.")
        return super().enforce_timezone(value)


class Window(serializers.Serializer):
    start = Timestamp(default=timezone.now)
    hours = serializers.IntegerField(min_value=1, max_value=24, required=False)


class Estimate(serializers.Serializer):
    model = serializers.CharField()
    metric = serializers.CharField()
    weekday = serializers.IntegerField()
    start_hour = serializers.IntegerField()
    hour_count = serializers.IntegerField()
    comparable_days = serializers.IntegerField()
    ticketed_days = serializers.IntegerField(allow_null=True)
    chance = serializers.FloatField(allow_null=True)
    level = serializers.ChoiceField(choices=["low", "moderate", "high", "insufficient_data"])
    revision = serializers.CharField()


class Activity(MapAccess, APIView):
    @extend_schema(parameters=[Window], responses=Estimate)
    def get(self, request, code, key):
        form = Window(data=request.query_params)
        form.is_valid(raise_exception=True)
        block = get_object_or_404(
            Block.objects.select_related("city").defer("city__snapshot", "city__atlas"),
            city_id=code,
            key=key,
        )
        return Response(
            activity(block, form.validated_data["start"], form.validated_data.get("hours"))
        )
