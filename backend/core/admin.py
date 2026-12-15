from urllib.parse import urlencode

from django.conf import settings
from django.contrib import admin
from django.contrib.auth.admin import UserAdmin
from django.core.exceptions import PermissionDenied
from django.template.response import TemplateResponse
from django.urls import path, reverse
from django.utils import timezone

from .models import (
    Block,
    City,
    Delivery,
    DriverSettings,
    GarageCar,
    Notification,
    PublicViolation,
    PushDevice,
    Stay,
    TaskRun,
    Ticket,
    User,
    Vehicle,
)
from .monitoring import inspect_workers

admin.site.index_template = "admin/core/index.html"


class RelatedRecords:
    related_records = ()
    change_form_template = "admin/core/related_records.html"

    def change_view(self, request, object_id, form_url="", extra_context=None):
        records = []
        for model, lookup in self.related_records:
            view = self.admin_site.get_model_admin(model)
            if view.has_view_permission(request):
                url = reverse(f"admin:core_{model._meta.model_name}_changelist")
                query = urlencode({lookup: object_id})
                records.append((model._meta.verbose_name_plural, f"{url}?{query}"))
        context = {**(extra_context or {}), "related_records": records}
        return super().change_view(request, object_id, form_url, context)


@admin.register(User)
class AccountAdmin(RelatedRecords, UserAdmin):
    related_records = (
        (Vehicle, "user_id"),
        (Ticket, "vehicle__user_id"),
        (Stay, "user_id"),
        (Notification, "ticket__vehicle__user_id"),
        (PushDevice, "session__user_id"),
        (Delivery, "user_id"),
    )
    ordering = ("email",)
    list_display = ("email", "first_name", "last_name", "is_staff", "is_active")
    search_fields = ("email", "first_name", "last_name")
    fieldsets = (
        (None, {"fields": ("email", "first_name", "last_name", "password")}),
        *UserAdmin.fieldsets[2:],
    )
    add_fieldsets = (
        (None, {"fields": ("email", "first_name", "last_name", "password1", "password2")}),
    )


class ReadOnlyAdmin(admin.ModelAdmin):
    actions = None
    show_full_result_count = False
    show_facets = admin.ShowFacets.NEVER
    list_per_page = 50
    related_lookups = ()

    def lookup_allowed(self, lookup, value, request=None):
        # Limit direct URL filters too, including on excluded secrets like device tokens.
        if lookup in self.related_lookups:
            return True
        return any(
            lookup == key or lookup.startswith(f"{key}__") for key in self.list_filter
        ) and super().lookup_allowed(lookup, value, request)

    def has_add_permission(self, request):
        return False

    def has_delete_permission(self, request, obj=None):
        return False

    def has_change_permission(self, request, obj=None):
        return False


@admin.register(City)
class CityAdmin(RelatedRecords, ReadOnlyAdmin):
    related_records = ((Block, "city__code__exact"), (PublicViolation, "city__code__exact"))
    list_display = ("code", "coverage_end", "last_success", "next_check", "failures")
    exclude = ("snapshot", "lease")

    def get_queryset(self, request):
        return super().get_queryset(request).defer("snapshot")


@admin.register(Block)
class BlockAdmin(ReadOnlyAdmin):
    list_display = ("street", "number", "city_id", "tickets", "key")
    list_filter = ("city",)
    search_fields = ("street", "key", "number__exact")
    ordering = ("city_id", "street", "number")


@admin.register(PublicViolation)
class PublicViolationAdmin(ReadOnlyAdmin):
    list_display = ("ticket_number", "city_id", "issued_on", "status", "in_feed", "updated_at")
    list_filter = ("city", "in_feed", "issued_on", "status")
    search_fields = ("ticket_number",)
    ordering = ("-issued_on", "-id")

    def get_queryset(self, request):
        return super().get_queryset(request).defer("feature")


@admin.register(DriverSettings)
class DriverSettingsAdmin(ReadOnlyAdmin):
    list_display = ("user", "updated_at")
    search_fields = ("user__email",)
    exclude = ("preferences",)


@admin.register(GarageCar)
class GarageCarAdmin(ReadOnlyAdmin):
    list_display = ("plate", "state", "license_type", "name", "user", "updated_at")
    list_select_related = ("user",)
    search_fields = ("plate", "user__email", "name")
    exclude = ("snapshot",)


@admin.register(Stay)
class StayAdmin(ReadOnlyAdmin):
    related_lookups = ("user_id",)
    readonly_fields = ("saved_at",)
    list_display = (
        "start",
        "user",
        "city_id",
        "block_key",
        "hours",
        "left_at",
        "location_source",
        "current",
    )
    list_select_related = ("user",)
    list_filter = ("city", "location_source", "start")
    search_fields = ("user__email", "block_key", "client_id")


@admin.register(Vehicle)
class VehicleAdmin(RelatedRecords, ReadOnlyAdmin):
    related_records = ((Ticket, "vehicle_id"),)
    related_lookups = ("user_id",)
    readonly_fields = ("id", "confirmed_at")
    list_display = ("plate", "state", "user", "city_id", "last_success", "next_check", "failures")
    list_select_related = ("user",)
    list_filter = ("city", "state", "confirmed_at")
    search_fields = ("plate", "user__email", "id")
    exclude = ("lease",)


@admin.register(Ticket)
class TicketAdmin(RelatedRecords, ReadOnlyAdmin):
    related_records = ((Notification, "ticket_id"),)
    related_lookups = ("vehicle__user_id", "vehicle_id")
    list_display = ("number", "vehicle", "vehicle__user", "status", "balance", "updated_at")
    list_select_related = ("vehicle__user",)
    list_filter = ("vehicle__city", "updated_at")
    search_fields = ("number", "vehicle__plate", "vehicle__user__email")
    fields = ("number", "vehicle", "status", "balance", "updated_at", "details")
    readonly_fields = ("status", "balance", "updated_at")

    @admin.display
    def status(self, obj):
        return obj.details.get("status")

    @admin.display
    def balance(self, obj):
        cents = obj.details.get("balance_cents")
        return f"${cents / 100:,.2f}" if cents is not None else None


@admin.register(Notification)
class NotificationAdmin(ReadOnlyAdmin):
    related_lookups = ("ticket__vehicle__user_id", "ticket_id")
    readonly_fields = ("created_at",)
    list_display = (
        "created_at",
        "ticket",
        "ticket__vehicle",
        "ticket__vehicle__user",
        "event",
        "read_at",
    )
    list_select_related = ("ticket__vehicle__user",)
    list_filter = ("event", "created_at", "read_at")
    search_fields = ("ticket__number", "ticket__vehicle__plate", "ticket__vehicle__user__email")


@admin.register(PushDevice)
class PushDeviceAdmin(ReadOnlyAdmin):
    related_lookups = ("session__user_id",)
    list_display = ("id", "owner", "platform", "updated_at", "expires")
    list_filter = ("platform", "updated_at")
    search_fields = ("session__user__email",)
    fields = readonly_fields = ("id", "owner", "platform", "updated_at", "expires")
    ordering = ("-updated_at",)

    def get_queryset(self, request):
        return (
            super()
            .get_queryset(request)
            .select_related("session__user")
            .defer("token", "session__password_tag")
        )

    @admin.display(ordering="session__user__email")
    def owner(self, obj):
        return obj.session.user.email

    @admin.display(description="Session expires", ordering="session__expires_at")
    def expires(self, obj):
        return obj.session.expires_at


@admin.register(Delivery)
class DeliveryAdmin(ReadOnlyAdmin):
    related_lookups = ("user_id",)
    list_display = ("created_at", "user", "event", "channel", "state", "attempts", "due")
    list_select_related = ("user", "device")
    list_filter = ("state", "event", "created_at")
    search_fields = ("id", "user__email", "notification__ticket__number")
    fields = readonly_fields = (
        "id",
        "user",
        "event",
        "notification",
        "device",
        "channel",
        "created_at",
        "state",
        "attempts",
        "due",
    )
    ordering = ("-created_at",)

    @admin.display
    def channel(self, obj):
        return obj.device.get_platform_display() if obj.device_id else "Email"


@admin.register(TaskRun)
class TaskRunAdmin(ReadOnlyAdmin):
    list_display = (
        "started",
        "task",
        "queue",
        "state",
        "duration",
        "worker",
        "summary",
        "error_type",
    )
    list_filter = ("state", "task", "queue", "started_at", "worker")
    search_fields = ("task_id", "task", "worker", "error_type", "summary")
    fields = readonly_fields = (
        "task_id",
        "task",
        "state",
        "queue",
        "worker",
        "started",
        "finished",
        "duration",
        "summary",
        "error_type",
    )

    @admin.display(description="Started (UTC)", ordering="started_at")
    def started(self, obj):
        return obj.started_at.strftime("%Y-%m-%d %H:%M:%S")

    @admin.display(description="Finished (UTC)", ordering="finished_at")
    def finished(self, obj):
        return obj.finished_at.strftime("%Y-%m-%d %H:%M:%S") if obj.finished_at else None

    @admin.display(description="Duration")
    def duration(self, obj):
        end = timezone.now() if obj.state == TaskRun.State.RUNNING else obj.finished_at
        if end:
            return f"{(end - obj.started_at).total_seconds():.3f} s"
        return None

    def get_urls(self):
        return [
            path("workers/", self.admin_site.admin_view(self.workers), name="core_taskrun_workers"),
            *super().get_urls(),
        ]

    def workers(self, request):
        if not self.has_view_permission(request):
            raise PermissionDenied
        return TemplateResponse(
            request,
            "admin/core/taskrun/workers.html",
            {
                **self.admin_site.each_context(request),
                "opts": self.model._meta,
                "title": "Inspect Celery workers",
                "workers": inspect_workers(),
                "checked": timezone.now(),
                "schedule": settings.CELERY_BEAT_SCHEDULE.values(),
                "default_queue": settings.CELERY_TASK_DEFAULT_QUEUE,
            },
        )
