import re
from uuid import UUID

from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from drf_spectacular.utils import extend_schema
from rest_framework import generics, serializers
from rest_framework.response import Response
from rest_framework.views import APIView

from . import plate_limits
from .enrollment import enrollment_history, garage_checkers, monitoring_cities, registration_error
from .models import (
    Block,
    City,
    Delivery,
    DriverSettings,
    GarageCar,
    Notification,
    PushDevice,
    Stay,
    Ticket,
    User,
    Vehicle,
)
from .providers import (
    CHECKERS,
    fort_collins,
    montgomery,
    montgomery_portal,
    new_york_city,
    nyc_finance,
)
from .providers.syracuse_portal import PortalError
from .providers.ticket_diagnostics import CO_ADDED, FORT_COLLINS_REVIEW, colorado_review
from .public import Coordinates, Timestamp


class ExplicitConsent(serializers.BooleanField):
    def to_internal_value(self, data):
        if data is not True:
            raise serializers.ValidationError("Explicit confirmation required.")
        return True


class ParkingDisplay(serializers.Serializer):
    block = serializers.CharField(max_length=150, required=False, allow_blank=True)
    street = serializers.CharField(max_length=180, required=False, allow_blank=True)
    detail = serializers.CharField(max_length=300, required=False, allow_blank=True)
    blockID = serializers.IntegerField(required=False, min_value=-1, max_value=2147483647)
    rise = serializers.IntegerField(required=False, allow_null=True)


class StayData(Coordinates, serializers.ModelSerializer):
    start = Timestamp()
    hours = serializers.IntegerField(min_value=1, max_value=24)
    city = serializers.PrimaryKeyRelatedField(
        queryset=City.objects.filter(coverage_end__isnull=False).only("code")
    )
    consent = ExplicitConsent(write_only=True)
    left_at = Timestamp(required=False, allow_null=True)
    display = ParkingDisplay(required=False)
    current = serializers.BooleanField(required=False)
    replaces = serializers.UUIDField(write_only=True, required=False)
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
            "current",
            "display",
            "replaces",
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
        current = data.pop("current", None)
        replaces = data.pop("replaces", None)
        display = data.pop("display", {})
        User.objects.select_for_update().get(pk=request.user.pk)
        active = self.get_queryset().filter(current=True).first()
        if current and active and active.client_id != client_id and active.client_id != replaces:
            return Response(
                {"detail": "Your parking spot changed. Reload to check it."}, status=409
            )
        if current and left:
            return Response({"detail": "A departed stay cannot be active."}, status=400)
        if current and replaces and not active:
            return Response({"detail": "This stay is no longer active."}, status=409)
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
        if current and not created and not record.current:
            return Response({"detail": "This stay is no longer active."}, status=409)
        if not created and extend and not record.left_at and data["hours"] > record.hours:
            record.hours = data["hours"]
        if not created and any(getattr(record, k) != v for k, v in data.items()):
            return Response({"detail": "Existing stay differs."}, status=409)
        if left:
            if record.left_at and record.left_at != left:
                return Response({"detail": "Departure already recorded."}, status=409)
            record.left_at = left
        if current and active and active.pk != record.pk:
            active.current = False
            active.save(update_fields=["current"])
        if current is not None:
            record.current = current
        if left:
            record.current = False
        if display:
            record.display = record.display | display
        record.save(update_fields=["hours", "left_at", "current", "display"])
        from .friends.buddy import clear_inactive

        clear_inactive(request.user.pk)
        return Response(StayData(record).data, status=201 if created else 200)


def registration_rows(user, plate, state):
    # City-specific monitors share a single alert preference for the registration.
    return Vehicle.objects.filter(user=user, plate=plate, state=state)


def set_notifications(rows, enabled):
    rows.update(notifications_enabled=enabled)
    if not enabled:
        Delivery.objects.filter(notification__ticket__vehicle__in=rows, state="pending").update(
            state="cancelled"
        )


def enroll_vehicle(rows, history, **fields):
    return Vehicle.objects.get_or_create(
        defaults={
            **history,
            "notifications_enabled": lambda: not rows.filter(notifications_enabled=False).exists(),
        },
        **fields,
    )


class PlateField(serializers.CharField):
    def run_validation(self, data=serializers.empty):
        plate = super().run_validation(data)
        value = re.sub(r"[\s-]", "", plate.upper())
        if not re.fullmatch("[A-Z0-9]{1,10}", value):
            raise serializers.ValidationError("Invalid plate.")
        return value


class VehicleData(serializers.ModelSerializer):
    city = serializers.PrimaryKeyRelatedField(queryset=City.objects.only("code"))
    state = serializers.RegexField(r"^[A-Z]{2}$")
    plate = PlateField(max_length=18)
    confirmed = ExplicitConsent(write_only=True)

    class Meta:
        model = Vehicle
        fields = [
            "id",
            "city",
            "plate",
            "state",
            "license_type",
            "notifications_enabled",
            "source_updated_at",
            "confirmed",
            "confirmed_at",
            "last_success",
            "failures",
        ]
        read_only_fields = [
            "last_success",
            "failures",
            "source_updated_at",
            "notifications_enabled",
        ]

    def validate(self, data):
        if data["city"].pk not in CHECKERS:
            raise serializers.ValidationError({"city": "Ticket checks unavailable."})
        kind = data.get("license_type", "").upper()
        if error := registration_error(data["city"].pk, data["plate"], data["state"], kind):
            raise serializers.ValidationError(error)
        data["license_type"] = kind
        data.pop("confirmed")
        return data

    @transaction.atomic
    def create(self, validated_data):
        user, plate, state = (
            validated_data["user"],
            validated_data["plate"],
            validated_data["state"],
        )
        new_registration = plate_limits.start_registration(user, plate, state)
        rows = registration_rows(user, plate, state)
        history = enrollment_history(rows, city=validated_data["city"].pk)
        vehicle, created = enroll_vehicle(rows, history, **validated_data)
        if not created:
            raise serializers.ValidationError({"plate": "Already monitored."})
        if new_registration:
            colorado_review(vehicle, CO_ADDED)
        return vehicle


class FortCollinsConsent(serializers.Serializer):
    confirmed = ExplicitConsent()
    state = serializers.CharField(max_length=2)
    plate = PlateField(max_length=10)


class FortCollinsResult(serializers.Serializer):
    result = serializers.ChoiceField(choices=["no_vehicle_match", "review_required"])


class FortCollinsLookup(APIView):
    throttle_scope = "fort_collins"

    @extend_schema(request=FortCollinsConsent, responses={200: FortCollinsResult})
    def post(self, request, pk):
        consent = FortCollinsConsent(data=request.data)
        consent.is_valid(raise_exception=True)
        # A registration may have changed since the driver opened the prompt.
        vehicle = get_object_or_404(
            Vehicle,
            user=request.user,
            pk=pk,
            plate=consent.validated_data["plate"],
            state=consent.validated_data["state"],
        )
        headers = {"Cache-Control": "private, no-store"}
        try:
            result = fort_collins.lookup(vehicle.plate, vehicle.state)
        except PortalError:
            return Response(
                {"detail": "Fort Collins could not check this registration. Try again later."},
                status=503,
                headers=headers,
            )
        if result == "review_required":
            colorado_review(vehicle, FORT_COLLINS_REVIEW)
        return Response({"result": result}, headers=headers)


class Vehicles(generics.ListCreateAPIView):
    serializer_class = VehicleData

    @property
    def throttle_scope(self):
        return "vehicles" if self.request.method == "POST" else "private"

    def get_queryset(self):
        return Vehicle.objects.filter(user=self.request.user)

    def perform_create(self, serializer):
        serializer.save(user=self.request.user)


class GarageTicket(serializers.Serializer):
    ticket_number = serializers.CharField(max_length=100)
    issued_at = serializers.CharField(max_length=64, required=False, allow_null=True)
    description = serializers.CharField(max_length=4096)
    location_name = serializers.CharField(max_length=512, required=False, allow_blank=True)
    location_id = serializers.CharField(max_length=128, required=False, allow_blank=True)
    street_key = serializers.CharField(max_length=512, required=False, allow_blank=True)
    status = serializers.CharField(max_length=512)
    status_id = serializers.IntegerField(
        min_value=-2147483648, max_value=2147483647, required=False, allow_null=True
    )
    fine_cents = serializers.IntegerField(allow_null=True, min_value=-(10**10), max_value=10**10)
    balance_cents = serializers.IntegerField(allow_null=True, min_value=-(10**10), max_value=10**10)
    surcharge_cents = serializers.IntegerField(
        required=False, min_value=-(10**10), max_value=10**10
    )
    additional_fees_cents = serializers.IntegerField(
        required=False, min_value=-(10**10), max_value=10**10
    )
    firstSeen = serializers.IntegerField(
        required=False, min_value=-62135596800000, max_value=253402300799999
    )
    lastSeen = serializers.IntegerField(
        required=False, min_value=-62135596800000, max_value=253402300799999
    )


class CarSnapshot(serializers.Serializer):
    name = serializers.CharField(max_length=80, allow_blank=True)
    kind = serializers.ChoiceField(choices=["car", "plate"], required=False)
    plate_theme = serializers.ChoiceField(choices=["standard", "virginia"], required=False)
    added = serializers.IntegerField(
        required=False, min_value=-62135596800000, max_value=253402300799999
    )
    checked = serializers.IntegerField(
        required=False, min_value=-62135596800000, max_value=253402300799999
    )
    success = serializers.IntegerField(
        required=False, min_value=-62135596800000, max_value=253402300799999
    )
    retryAt = serializers.IntegerField(required=False, min_value=0, max_value=253402300799999)
    error = serializers.CharField(required=False, allow_blank=True, max_length=1024)
    tickets = GarageTicket(many=True, max_length=2500)


class Preferences(serializers.Serializer):
    name = serializers.CharField(max_length=150, allow_blank=True, required=False)
    email = serializers.CharField(max_length=254, allow_blank=True, required=False)
    avatar = serializers.CharField(max_length=850000, allow_blank=True, required=False)
    plan = serializers.CharField(max_length=32, allow_blank=True, required=False)
    theme = serializers.ChoiceField(choices=["system", "light", "dark"], required=False)
    classic = serializers.BooleanField(required=False)
    nearby = serializers.BooleanField(required=False)
    remind = serializers.BooleanField(required=False)
    lead = serializers.ChoiceField(choices=[5, 10, 15, 20, 30], required=False)
    remote = serializers.BooleanField(required=False)
    ticketAlerts = serializers.BooleanField(required=False)
    tourTips = serializers.ListField(
        child=serializers.ChoiceField(
            choices=("welcome", "search", "risk", "hourly", "parked", "vehicles", "discover")
        ),
        max_length=7,
        required=False,
    )

    def validate_avatar(self, value):
        if re.fullmatch(r"[a-zA-Z]{0,30}", value) or re.fullmatch(
            r"data:image/jpeg;base64,/9j/[A-Za-z0-9+/]*={0,2}", value
        ):
            return value
        raise serializers.ValidationError("Choose a JPEG photo or a profile icon.")


def car_data(car):
    return dict(
        {"tickets": [], "checked": 0, "success": 0},
        **car.snapshot,
        id=str(car.id),
        revision=car.revision,
        plate=car.plate,
        state=car.state,
        license_type=car.license_type,
        name=car.name,
    )


class AccountData(APIView):
    throttle_scope = "private"

    @extend_schema(responses={200: dict})
    def get(self, request):
        profile = DriverSettings.objects.filter(user=request.user).first()
        current = Stay.objects.filter(user=request.user, current=True).first()
        return Response(
            {
                "profile": profile.preferences if profile else {},
                "pushRegistered": PushDevice.objects.filter(
                    session=request.auth, platform="ios"
                ).exists(),
                "cars": [car_data(c) for c in GarageCar.objects.filter(user=request.user)],
                "current": StayData(current).data if current else None,
            }
        )

    @extend_schema(request=Preferences, responses={200: Preferences})
    @transaction.atomic
    def put(self, request):
        form = Preferences(data=request.data)
        form.is_valid(raise_exception=True)
        row, _ = DriverSettings.objects.select_for_update().get_or_create(user=request.user)
        changes = dict(form.validated_data)
        if "tourTips" in changes:
            # SwiftUI can surface consecutive tips before an earlier save finishes.
            # Merge under the same account lock across requests and devices.
            changes["tourTips"] = sorted(
                set(row.preferences.get("tourTips", ())).union(changes["tourTips"])
            )
        row.preferences.update(changes)
        row.save()
        return Response(row.preferences)


class EditCar(CarSnapshot):
    revision = serializers.IntegerField(min_value=1)


class GarageDetail(APIView):
    throttle_scope = "private"

    @extend_schema(request=EditCar, responses={200: dict})
    @transaction.atomic
    def put(self, request, pk):
        form = EditCar(data=request.data)
        form.is_valid(raise_exception=True)
        car = get_object_or_404(GarageCar.objects.select_for_update(), user=request.user, pk=pk)
        values = form.validated_data
        if values.pop("revision") != car.revision:
            return Response({"detail": "Vehicle changed. Reload before editing."}, status=409)
        car.name = values.pop("name")
        car.snapshot = values
        car.revision += 1
        car.save()
        return Response(car_data(car))

    @extend_schema(responses={204: None})
    def delete(self, request, pk):
        car = get_object_or_404(GarageCar, user=request.user, pk=pk)
        revision = serializers.IntegerField(min_value=1, max_value=2147483647).run_validation(
            request.query_params.get("revision")
        )
        if not GarageCar.objects.filter(pk=car.pk, revision=revision).delete()[0]:
            return Response({"detail": "Vehicle changed. Reload before removing."}, status=409)
        return Response(status=204)


class GarageRegistration(serializers.Serializer):
    car = CarSnapshot(required=False)
    importing = serializers.BooleanField(default=False)
    plate = PlateField(max_length=18)
    state = serializers.ChoiceField(choices=sorted(nyc_finance.STATES))
    license_type = serializers.CharField(max_length=3, required=False)
    notifications_enabled = serializers.BooleanField(required=False)
    confirmed = ExplicitConsent()


class GarageMonitoring(APIView):
    """One signed-in save covers current and future garage cities. Retrying preserves history."""

    throttle_scope = "vehicles"

    @extend_schema(request=GarageRegistration, responses={200: VehicleData(many=True)})
    @transaction.atomic
    def post(self, request):
        registration = GarageRegistration(data=request.data)
        registration.is_valid(raise_exception=True)
        fields = registration.validated_data
        notifications = fields.pop("notifications_enabled", None)
        snapshot = fields.pop("car", None)
        importing = fields.pop("importing")
        plate, state = fields["plate"], fields["state"]
        kind = fields.get("license_type", "").upper()
        cities = monitoring_cities()
        destinations = {}
        for code in cities:
            if code == montgomery.CODE and state not in montgomery_portal.STATES:
                continue
            license_type = kind if code == new_york_city.CODE else ""
            if error := registration_error(code, plate, state, license_type):
                raise serializers.ValidationError(error)
            destinations[code] = license_type
        if snapshot is not None and len(cities) != len(garage_checkers()):
            raise serializers.ValidationError(
                {"city": "Some monitoring cities are not ready. Try again."}
            )
        if not destinations:
            raise serializers.ValidationError({"city": "Ticket monitoring is unavailable."})

        new_registration = plate_limits.start_registration(request.user, plate, state)
        rows = registration_rows(request.user, plate, state)
        history = enrollment_history(
            rows, cities=cities, license_type=kind if kind in nyc_finance.LICENSE_TYPES else ""
        )
        vehicles = []
        for code, license_type in destinations.items():
            vehicle, _ = enroll_vehicle(
                rows,
                history,
                user=request.user,
                plate=plate,
                state=state,
                city_id=code,
                license_type=license_type,
            )
            vehicles.append(vehicle)
        # Keep the old response shape for installed apps. Replaying the save must
        # never replace newer garage metadata or change a registration in place.
        first = vehicles[0]
        plate_limits.check_garage_capacity(request.user, first.plate)
        values = dict(snapshot or {})
        name = values.pop("name", "")
        car, created = GarageCar.objects.select_for_update().get_or_create(
            user=request.user,
            plate=first.plate,
            defaults={
                "state": first.state,
                "license_type": fields.get("license_type", "").upper(),
                "name": name,
                "snapshot": values,
            },
        )
        if not created:
            if (
                car.state != first.state
                or car.license_type != fields.get("license_type", "").upper()
            ):
                raise serializers.ValidationError(
                    {"plate": "This plate already has a different registration."}
                )
            if (
                importing
                and car.snapshot
                and snapshot is not None
                and (car.name != name or car.snapshot != values)
            ):
                raise serializers.ValidationError(
                    {
                        "plate": "This vehicle is already saved with different details. Review it before importing."
                    }
                )
            if not car.snapshot and snapshot is not None:
                car.name = name
                car.snapshot = values
                car.revision += 1
                car.save()
        if notifications is not None:
            set_notifications(rows, notifications)
            for vehicle in vehicles:
                vehicle.notifications_enabled = notifications
        if new_registration:
            colorado_review(first, CO_ADDED)
        return Response(VehicleData(vehicles, many=True).data)


class GarageRegistrationDetail(generics.DestroyAPIView):
    """Stop all locations and license types for one account registration."""

    throttle_scope = "private"
    serializer_class = VehicleData

    def get_queryset(self):
        return Vehicle.objects.filter(user=self.request.user)

    @transaction.atomic
    def destroy(self, request, *args, **kwargs):
        plate_limits.lock_account(request.user)
        vehicle = self.get_object()
        self.perform_destroy(vehicle)
        plate_limits.stopped_registration(request.user, vehicle.plate, vehicle.state)
        return Response(status=204)

    def perform_destroy(self, instance):
        registration_rows(self.request.user, instance.plate, instance.state).delete()


class VehicleNotifications(serializers.Serializer):
    notifications_enabled = serializers.BooleanField()


class VehicleDetail(GarageRegistrationDetail):
    def perform_destroy(self, instance):
        # Existing clients confirm deletion for one subscription only.
        instance.delete()

    @extend_schema(request=VehicleNotifications, responses={200: VehicleNotifications})
    @transaction.atomic
    def patch(self, request, pk):
        plate_limits.lock_account(request.user)
        vehicle = self.get_object()
        form = VehicleNotifications(data=request.data)
        form.is_valid(raise_exception=True)
        rows = registration_rows(request.user, vehicle.plate, vehicle.state)
        set_notifications(rows, form.validated_data["notifications_enabled"])
        return Response(form.data)


class TicketData(serializers.ModelSerializer):
    class Meta:
        model = Ticket
        fields = ["id", "public_id", "vehicle", "number", "details", "updated_at"]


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
