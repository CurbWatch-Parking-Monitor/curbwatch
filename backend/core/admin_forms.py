"""Forms for account data and operations in the staff console."""

import json
import uuid
from datetime import date, datetime

from django import forms
from django.core.exceptions import ValidationError
from django.utils import timezone
from django.utils.crypto import salted_hmac
from rest_framework.exceptions import ValidationError as APIValidationError

from . import plate_limits, webpush
from .delivery import MESSAGES
from .devices import DeviceRegistration
from .models import (
    Block,
    Delivery,
    DriverSettings,
    GarageCar,
    Notification,
    PushDevice,
    Session,
    Stay,
    TaskRun,
    Ticket,
    Vehicle,
)
from .private import ParkingDisplay, PlateField, Preferences, VehicleData
from .providers import nyc_finance
from .providers.issuers import SOURCE_KEYS


class VehicleForm(forms.ModelForm):
    plate = forms.CharField(max_length=18, help_text="Spaces and hyphens are removed.")
    license_type = forms.ChoiceField(
        required=False,
        choices=[("", "Not used"), *[(s, s) for s in nyc_finance.LICENSE_TYPES]],
        help_text="Required for New York City only. Select PAS for a passenger car.",
    )
    confirmed = forms.BooleanField(
        required=False, label="I have the owner’s authorization to monitor this registration."
    )

    class Meta:
        model = Vehicle
        fields = ("user", "city", "plate", "state", "license_type", "notifications_enabled")
        help_texts = {
            "notifications_enabled": (
                "Alerts are shared across cities for this user, plate and state. "
                "A new monitor inherits any existing setting. Muting cancels pending alerts."
            )
        }

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if self.instance._state.adding:
            self.fields["confirmed"].required = True
        else:
            self.fields[
                "confirmed"
            ].label = "The owner authorized this registration change and history reset."
            self.fields["confirmed"].help_text = (
                "Required only when changing the plate, state, city or license type. "
                "Confirming a change clears this monitor’s old tickets, notifications, "
                "queued deliveries and developer access, and starts a fresh check."
            )

    def clean(self):
        data = super().clean()
        if self.errors:
            return data
        data["state"] = data["state"].upper()
        vehicle = self.instance

        def unchanged():
            return data["city"].pk == vehicle.city_id and all(
                data[k] == getattr(vehicle, k) for k in ("plate", "state", "license_type")
            )

        self.reset_monitor = False
        if unchanged():
            return data

        # Keep the provider rules and canonical registration identical to API enrollment.
        form = VehicleData(data={**data, "city": data["city"].pk, "confirmed": True})
        if not form.is_valid():
            for field, errors in form.errors.items():
                self.add_error(field, errors)
            return data
        data.update(form.validated_data)
        self.reset_monitor = not vehicle._state.adding and not unchanged()
        if self.reset_monitor and not data.get("confirmed"):
            self.add_error("confirmed", "Confirm the registration change and history reset.")
        # A support correction uses a monitoring slot but isn't activity by the driver.
        try:
            plate_limits.needs_slot(
                data["user"], data["plate"], data["state"], replacing=vehicle.pk
            )
        except plate_limits.RegistrationLimit as exc:
            self.add_error("plate", exc.detail["detail"])
        return data


def validated_json(serializer, value):
    form = serializer(data={} if value is None else value)
    if not form.is_valid():
        raise ValidationError([f"{key} – {errors[0]}" for key, errors in form.errors.items()])
    if value and value.keys() - form.fields.keys():
        raise ValidationError("Use only the listed fields.")
    return form.validated_data


class DriverSettingsForm(forms.ModelForm):
    profile = forms.JSONField(
        required=False,
        help_text="Profile fields (JSON). " + ", ".join(Preferences().fields),
    )

    class Meta:
        model = DriverSettings
        fields = ("user",)

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        preferences = self.instance.preferences
        self.initial["profile"] = {
            key: preferences[key] for key in Preferences().fields if key in preferences
        }

    def clean_profile(self):
        profile = validated_json(Preferences, self.cleaned_data["profile"])
        # Preserve server-managed data such as the document acceptance receipt.
        preferences = self.instance.preferences
        for key in self.initial["profile"]:
            preferences.pop(key, None)
        preferences.update(profile)
        return profile


class GarageCarForm(forms.ModelForm):
    plate = forms.CharField(
        max_length=18, help_text="This saved car is independent of city monitors."
    )
    state = forms.ChoiceField(choices=[(s, s) for s in sorted(nyc_finance.STATES)])
    license_type = forms.ChoiceField(
        required=False, choices=[("", "Not used"), *[(s, s) for s in nyc_finance.LICENSE_TYPES]]
    )
    reset_history = forms.BooleanField(
        required=False, label="Clear the saved lookup history for a changed registration."
    )

    class Meta:
        model = GarageCar
        fields = ("user", "name", "plate", "state", "license_type")

    def clean_plate(self):
        try:
            return PlateField().run_validation(self.cleaned_data["plate"])
        except APIValidationError as exc:
            raise ValidationError(exc.detail) from exc

    def clean(self):
        data = super().clean()
        car = self.instance
        if self.errors:
            return data
        if car._state.adding:
            plate_limits.lock_account(data["user"])
            try:
                plate_limits.check_garage_capacity(data["user"], data["plate"])
            except plate_limits.GarageFull as exc:
                self.add_error("plate", exc.detail["detail"])
            return data
        if any(data[key] != getattr(car, key) for key in ("plate", "state", "license_type")):
            if car.snapshot and not data.get("reset_history"):
                self.add_error("reset_history", "Confirm the saved lookup history reset.")
            car.snapshot = {}
        car.revision += 1
        return data


class StayForm(forms.ModelForm):
    display = forms.JSONField(
        required=False,
        help_text="Optional map labels (JSON). " + ", ".join(ParkingDisplay().fields),
    )

    def clean_display(self):
        return validated_json(ParkingDisplay, self.cleaned_data["display"])

    class Meta:
        model = Stay
        exclude = ("saved_at",)

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if "left_at" in self.fields:
            self.fields["left_at"].required = False
            self.fields["client_id"].initial = uuid.uuid4

    def clean(self):
        data = super().clean()
        for field, low, high in (("latitude", -90, 90), ("longitude", -180, 180), ("hours", 1, 24)):
            if field in data and not low <= data[field] <= high:
                self.add_error(field, f"Enter a value from {low} to {high}.")
        if data.get("left_at") and data.get("start") and data["left_at"] < data["start"]:
            self.add_error("left_at", "Departure precedes start.")
        if data.get("current") and data.get("left_at"):
            self.add_error("current", "A completed stay cannot be current.")
        if (
            data.get("block_key")
            and data.get("city")
            and {"block_key", "city"}.intersection(self.changed_data)
            and not Block.objects.filter(city=data["city"], key=data["block_key"]).exists()
        ):
            self.add_error("block_key", "Unknown block for this city.")
        return data


class TicketForm(forms.ModelForm):
    ticket_status = forms.CharField(label="Status", required=False)
    balance_cents = forms.IntegerField(required=False)
    description = forms.CharField(required=False)
    details = forms.JSONField(
        label="Other details",
        required=False,
        help_text="Optional JSON object. The next provider check may replace ticket details.",
    )

    class Meta:
        model = Ticket
        fields = ("vehicle", "number", "details")

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if self.instance.pk:
            extra = self.instance.details.copy()
            self.initial["ticket_status"] = extra.pop("status", None)
            self.initial["balance_cents"] = extra.pop("balance_cents", None)
            self.initial["description"] = extra.pop("description", None)
            extra.pop("ticket_number", None)
            self.initial["details"] = extra

    def clean_details(self):
        details = self.cleaned_data["details"]
        if details is None:
            details = {}
        if not isinstance(details, dict) or not SOURCE_KEYS.isdisjoint(details):
            raise ValidationError("Use a JSON object without badge or officer identifiers.")
        for name in ("ticket_status", "balance_cents", "description"):
            if name in self.data and name in self.cleaned_data:
                key = "status" if name == "ticket_status" else name
                details[key] = self.cleaned_data[name]
        if (
            self.instance.pk
            and "ticket_status" in self.data
            and "ticket_status" in self.changed_data
        ):
            details.pop("status_id", None)
        for field in ("balance_cents", "fine_cents", "status_id"):
            if details.get(field) is not None and type(details[field]) is not int:
                raise ValidationError(f"{field} must be an integer or null.")
        for field in ("description", "status"):
            if details.get(field) is not None and not isinstance(details[field], str):
                raise ValidationError(f"{field} must be text or null.")
        try:
            for field in ("issue_day", "issued_on"):
                if details.get(field) is not None:
                    date.fromisoformat(details[field])
            if details.get("issued_at") is not None:
                datetime.fromisoformat(details["issued_at"])
            json.dumps(details, allow_nan=False)
        except (TypeError, ValueError) as exc:
            raise ValidationError("Use ISO dates and finite numbers.") from exc
        if "number" in self.cleaned_data:
            details["ticket_number"] = self.cleaned_data["number"]
        return details


class NotificationForm(forms.ModelForm):
    event = forms.ChoiceField(
        choices=(("new", "New ticket"), ("changed", "Changed ticket")),
        help_text="This changes the in-app inbox only. No email or push is sent.",
    )

    class Meta:
        model = Notification
        fields = ("ticket", "event", "read_at")

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if "read_at" in self.fields:
            self.fields["read_at"].required = False


class DeviceForm(forms.ModelForm):
    # Neither the Session primary key nor the old token may be sent to the browser.
    active_session = forms.ChoiceField(label="Active session", required=False)
    registration = forms.CharField(
        label="New device token or web subscription",
        widget=forms.PasswordInput(attrs={"autocomplete": "new-password"}),
        required=False,
        max_length=4096,
        help_text="Write only. Leave blank to retain the existing registration.",
    )

    class Meta:
        model = PushDevice
        fields = ("platform",)

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if not self.instance._state.adding:
            return
        self.sessions = {}
        user_id = self.owner_id
        if user_id.isdecimal() and len(user_id) <= 19 and int(user_id) < 2**63:
            sessions = (
                Session.objects.select_related("user")
                .filter(
                    user_id=user_id,
                    user__is_active=True,
                    expires_at__gt=timezone.now(),
                    pushdevice=None,
                )
                .order_by("-expires_at")
            )
            for session in sessions:
                if session.password_tag == session.user.get_session_auth_hash():
                    key = salted_hmac("admin-device-session", session.pk).hexdigest()
                    self.sessions[key] = session
        field = self.fields["active_session"]
        field.required = True
        field.choices = [
            (
                key,
                f"{s.user} · {'Browser' if s.browser else 'Mobile'} · expires {s.expires_at:%F %T} UTC",
            )
            for key, s in self.sessions.items()
        ]
        if not self.sessions:
            field.help_text = (
                "Open Users and select Add push device on an account with an active, "
                "unregistered session."
            )

    def clean(self):
        data = super().clean()
        platform = data.get("platform")
        if not platform or self.errors:
            return data
        if self.instance._state.adding:
            self.instance.session = self.sessions[data["active_session"]]
        if self.instance.session.browser != (platform == "web"):
            self.add_error(
                "platform", "Use Web for a browser session and iOS or Android for mobile."
            )
        token = data.get("registration")
        if not token:
            if self.instance._state.adding or platform != self.instance.platform:
                self.add_error("registration", "Enter a new registration for this platform.")
            return data
        try:
            if platform == "web":
                token = json.dumps(webpush.validate_subscription(json.loads(token)), sort_keys=True)
            else:
                form = DeviceRegistration(data={"platform": platform, "token": token})
                form.is_valid(raise_exception=True)
                token = form.validated_data["token"]
        except (ValueError, APIValidationError):
            self.add_error("registration", "Invalid device registration.")
            return data
        if (
            PushDevice.objects.filter(platform=platform, token=token)
            .exclude(pk=self.instance.pk)
            .exists()
        ):
            self.add_error("registration", "This registration is already in use.")
        self.instance.token = token
        return data


class DeliveryForm(forms.ModelForm):
    event = forms.ChoiceField(choices=[(code, msg[0]) for code, msg in MESSAGES.items()])
    state = forms.ChoiceField(
        choices=[(s, s.title()) for s in ("cancelled", "pending", "failed", "sent")],
        help_text="Pending deliveries can send real email or push alerts at the due time.",
    )

    class Meta:
        model = Delivery
        fields = ("user", "event", "notification", "device", "state", "attempts", "due")

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if "notification" in self.fields:
            self.fields["notification"].required = False
            self.fields["device"].required = False
        if self.instance._state.adding:
            self.initial["state"] = "cancelled"

    def clean(self):
        data = super().clean()
        user, device, item = data.get("user"), data.get("device"), data.get("notification")
        if device and (device.session.user != user or not item):
            self.add_error("device", "Choose a device belonging to this ticket recipient.")
        if data.get("event") in ("new_ticket", "ticket_status"):
            if not item or item.ticket.vehicle.user != user:
                self.add_error("notification", "Choose a notification belonging to this recipient.")
            elif data.get("state") == "pending" and not item.ticket.vehicle.notifications_enabled:
                self.add_error("state", "This registration is muted.")
        elif item:
            self.add_error("notification", "Only ticket events can use a notification.")
        return data


class TaskRunForm(forms.ModelForm):
    class Meta:
        model = TaskRun
        fields = "__all__"
        help_texts = {"task": "Editing run history does not start, stop or retry a worker task."}

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        if "finished_at" in self.fields:
            self.fields["finished_at"].required = False

    def clean(self):
        data = super().clean()
        start, end = data.get("started_at"), data.get("finished_at")
        if start and end and end < start:
            self.add_error("finished_at", "Finish time precedes start.")
        if data.get("state") == TaskRun.State.RUNNING and end:
            self.add_error("finished_at", "A running task cannot have a finish time.")
        return data
