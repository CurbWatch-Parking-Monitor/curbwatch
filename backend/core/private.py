import re
from uuid import UUID

from django.conf import settings
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from drf_spectacular.utils import extend_schema
from rest_framework import generics, serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from .models import Block, City, Notification, Stay, Ticket, Vehicle
from .providers import CHECKERS
from .public import Coordinates, Timestamp


class ExplicitConsent(serializers.BooleanField):
    def to_internal_value(self, data):
        if data is not True:
            raise serializers.ValidationError("Explicit confirmation required.")
        return True


class StayData(Coordinates, serializers.ModelSerializer):
    start = Timestamp()
    hours = serializers.IntegerField(min_value=1, max_value=24)
    city = serializers.PrimaryKeyRelatedField(queryset=City.objects.only("code"))
    consent = ExplicitConsent(write_only=True)
    left_at = Timestamp(required=False, allow_null=True)
    extend = serializers.BooleanField(write_only=True, default=False)

    class Meta:
        model = Stay
        fields = [
            "client_id",
            "city",
            "block_key",
            "start",
            "hours",
            "latitude",
            "longitude",
            "location_source",
            "left_at",
            "extend",
            "saved_at",
            "consent",
        ]
        validators = []

    def validate(self, data):
        data.pop("consent")
        if data.get("left_at") and data["left_at"] < data["start"]:
            raise serializers.ValidationError({"left_at": "Departure precedes start."})
        return data


class Stays(generics.ListCreateAPIView):
    serializer_class = StayData
    throttle_scope = "private"

    def get_queryset(self):
        return Stay.objects.filter(user=self.request.user)

    @transaction.atomic
    @extend_schema(responses={200: StayData, 201: StayData})
    def post(self, request):
        form = StayData(data=request.data)
        form.is_valid(raise_exception=True)
        data = form.validated_data
        left = data.pop("left_at", None)
        extend = data.pop("extend")
        client_id = data.pop("client_id")
        data.setdefault("block_key", "")
        if (
            data["block_key"]
            and not Block.objects.filter(city=data["city"], key=data["block_key"]).exists()
            and not self.get_queryset().filter(client_id=client_id).exists()
        ):
            raise serializers.ValidationError({"block_key": "Unknown block for this city."})
        record, created = (
            self.get_queryset()
            .select_for_update()
            .get_or_create(user=request.user, client_id=client_id, defaults=data)
        )
        if not created and extend and not record.left_at and data["hours"] > record.hours:
            record.hours = data["hours"]
        if not created and any(getattr(record, k) != v for k, v in data.items()):
            return Response({"detail": "Existing stay differs."}, status=409)
        if left:
            if record.left_at and record.left_at != left:
                return Response({"detail": "Departure already recorded."}, status=409)
            record.left_at = left
        if extend or left:
            record.save(update_fields=["hours", "left_at"])
        return Response(StayData(record).data, status=201 if created else 200)


class VehicleData(serializers.ModelSerializer):
    city = serializers.PrimaryKeyRelatedField(queryset=City.objects.only("code"))
    state = serializers.RegexField(r"^[A-Z]{2}$")
    plate = serializers.CharField(max_length=18)
    confirmed = ExplicitConsent(write_only=True)

    class Meta:
        model = Vehicle
        fields = [
            "id",
            "city",
            "plate",
            "state",
            "confirmed",
            "confirmed_at",
            "last_success",
            "failures",
        ]
        read_only_fields = ["last_success", "failures"]

    def validate_plate(self, plate):
        value = re.sub(r"[\s-]", "", plate.upper())
        if not re.fullmatch("[A-Z0-9]{1,10}", value):
            raise serializers.ValidationError("Invalid plate.")
        return value

    def validate(self, data):
        if not settings.ENABLE_CHECKS or data["city"].pk not in CHECKERS:
            raise serializers.ValidationError({"city": "Ticket checks unavailable."})
        data.pop("confirmed")
        return data

    def create(self, validated_data):
        vehicle, created = Vehicle.objects.get_or_create(**validated_data)
        if not created:
            raise serializers.ValidationError({"plate": "Already monitored."})
        return vehicle


class Vehicles(generics.ListCreateAPIView):
    serializer_class = VehicleData

    @property
    def throttle_scope(self):
        return "vehicles" if self.request.method == "POST" else "private"

    def get_queryset(self):
        return Vehicle.objects.filter(user=self.request.user)

    def perform_create(self, serializer):
        serializer.save(user=self.request.user)


class StopMonitoring(generics.DestroyAPIView):
    throttle_scope = "private"
    serializer_class = VehicleData

    def get_queryset(self):
        return Vehicle.objects.filter(user=self.request.user)


class TicketData(serializers.ModelSerializer):
    class Meta:
        model = Ticket
        fields = ["id", "vehicle", "number", "details", "updated_at"]


class Tickets(generics.ListAPIView):
    throttle_scope = "private"
    serializer_class = TicketData

    def get_queryset(self):
        tickets = Ticket.objects.filter(vehicle__user=self.request.user)
        if (identifier := self.request.query_params.get("vehicle")) is not None:
            try:
                tickets = tickets.filter(vehicle_id=UUID(identifier))
            except ValueError:
                raise serializers.ValidationError({"vehicle": "Expected a vehicle UUID."}) from None
        return tickets


class NotificationData(serializers.ModelSerializer):
    class Meta:
        model = Notification
        fields = ["id", "ticket", "event", "created_at", "read_at"]


class Notifications(generics.ListAPIView):
    throttle_scope = "private"
    serializer_class = NotificationData

    def get_queryset(self):
        return Notification.objects.filter(ticket__vehicle__user=self.request.user)


class ReadNotification(APIView):
    throttle_scope = "private"

    @extend_schema(request=None, responses=NotificationData)
    def post(self, request, pk):
        item = get_object_or_404(Notification, pk=pk, ticket__vehicle__user=request.user)
        if not item.read_at:
            item.read_at = timezone.now()
            item.save(update_fields=["read_at"])
        return Response(NotificationData(item).data)
