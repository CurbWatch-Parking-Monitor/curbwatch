import json
from urllib.parse import urlencode

from django.conf import settings
from django.contrib import admin
from django.contrib.auth.admin import GroupAdmin, UserAdmin
from django.contrib.auth.models import Group
from django.core.cache import cache
from django.core.exceptions import PermissionDenied, ValidationError
from django.db import connection
from django.db.models import Q
from django.http import Http404, HttpResponseRedirect
from django.template.response import TemplateResponse
from django.urls import path, reverse
from django.utils import timezone
from django.utils.decorators import method_decorator
from django.views.decorators.debug import sensitive_post_parameters

from core.atlas import legacy

from . import plate_limits
from .admin_forms import (
    DeliveryForm,
    DeviceForm,
    DriverSettingsForm,
    GarageCarForm,
    NotificationForm,
    StayForm,
    TaskRunForm,
    TicketForm,
    VehicleForm,
)
from .admin_maps import (
    BlockForm,
    CityForm,
    ViolationForm,
    change_map,
    refresh_archive,
    save_violation,
)
from .admin_runs import RunActions
from .developer.models import clear_vehicle_results
from .enrollment import enrollment_history
from .models import (
    AbuseReport,
    Block,
    City,
    ContactInquiry,
    Delivery,
    DriverSettings,
    GarageCar,
    Notification,
    PlateReview,
    PublicViolation,
    PushDevice,
    Stay,
    TaskRun,
    Ticket,
    User,
    Vehicle,
)
from .monitoring import inspect_workers
from .private import registration_rows, set_notifications
from .providers import CHECKERS, IMPORTERS, denver
from .providers.ticket_diagnostics import (
    AWAITING_VERIFICATION,
    CO_ADDED,
    COLORADO_REVIEW,
    REVIEW_CITIES,
    colorado_review,
    review_key,
)


class RelatedRecords:
    related_records = ()
    change_form_template = "admin/core/related_records.html"

    def change_view(self, request, object_id, form_url="", extra_context=None):
        records = []
        additions = []
        for model, lookup in self.related_records:
            view = self.admin_site.get_model_admin(model)
            if view.has_view_permission(request):
                url = reverse(f"admin:core_{model._meta.model_name}_changelist")
                query = urlencode({lookup: object_id})
                records.append((model._meta.verbose_name_plural, f"{url}?{query}"))
            if model is not Vehicle and "__" not in lookup and view.has_add_permission(request):
                url = reverse(f"admin:core_{model._meta.model_name}_add")
                query = urlencode({lookup.removesuffix("_id"): object_id})
                additions.append((model._meta.verbose_name, f"{url}?{query}"))
        context = {**(extra_context or {}), "related_records": records, "additions": additions}
        return super().change_view(request, object_id, form_url, context)


admin.site.unregister(Group)


@admin.register(Group)
class StaffGroupAdmin(GroupAdmin):
    def get_readonly_fields(self, request, obj=None):
        # Group editors must not be able to grant themselves permissions indirectly.
        return () if request.user.is_superuser else ("permissions",)


@admin.register(User)
class AccountAdmin(RelatedRecords, UserAdmin):
    related_records = (
        (Vehicle, "user_id"),
        (GarageCar, "user_id"),
        (DriverSettings, "user_id"),
        (Ticket, "vehicle__user_id"),
        (Stay, "user_id"),
        (Notification, "ticket__vehicle__user_id"),
        (PushDevice, "session__user_id"),
        (Delivery, "user_id"),
    )

    # Staff can support ordinary accounts without granting themselves privileges.
    def get_fieldsets(self, request, obj=None):
        if obj and not self.has_change_permission(request, obj):
            return (
                (None, {"fields": ("email", "first_name", "last_name", "is_active", "is_staff")}),
            )
        return super().get_fieldsets(request, obj)

    def get_readonly_fields(self, request, obj=None):
        if obj and not request.user.is_superuser:
            return ("is_staff", "is_superuser", "groups", "user_permissions")
        return ()

    def has_change_permission(self, request, obj=None):
        return super().has_change_permission(request, obj) and (
            not obj or request.user.is_superuser or not (obj.is_staff or obj.is_superuser)
        )

    def has_delete_permission(self, request, obj=None):
        return super().has_delete_permission(request, obj) and (
            not obj or request.user.is_superuser or not (obj.is_staff or obj.is_superuser)
        )

    def render_change_form(self, request, context, add=False, change=False, form_url="", obj=None):
        if obj and change:
            vehicles = self.admin_site.get_model_admin(Vehicle)
            context.update(
                can_add_vehicle=vehicles.has_add_permission(request),
                can_add_device=self.admin_site.get_model_admin(PushDevice).has_add_permission(
                    request
                ),
            )
            if vehicles.has_view_permission(request):
                context.update(
                    monitors=obj.vehicle_set.select_related("city").defer("city__snapshot"),
                    can_view_vehicle=True,
                    can_edit_vehicle=vehicles.has_change_permission(request),
                    can_delete_vehicle=vehicles.has_delete_permission(request),
                )
        return super().render_change_form(request, context, add, change, form_url, obj)

    ordering = ("email",)
    list_display = ("email", "first_name", "last_name", "is_staff", "is_active")
    search_fields = ("email", "first_name", "last_name")
    fieldsets = (
        (None, {"fields": ("email", "first_name", "last_name", "password")}),
        *UserAdmin.fieldsets[2:],
    )
    add_fieldsets = (
        (
            None,
            {
                "fields": (
                    "email",
                    "first_name",
                    "last_name",
                    "usable_password",
                    "password1",
                    "password2",
                )
            },
        ),
    )


class RecordAdmin(admin.ModelAdmin):
    """Use Django's per-model grants, retaining the existing filter allowlist."""

    fixed_on_change = ()
    view_fields = ()
    actions = None
    show_full_result_count = False
    show_facets = admin.ShowFacets.NEVER
    list_per_page = 50
    related_lookups = ()

    def get_queryset(self, request):
        queryset = super().get_queryset(request)
        if (
            self.list_select_related
            and getattr(request.resolver_match, "url_name", None) == "autocomplete"
        ):
            return queryset.select_related(*self.list_select_related)
        return queryset

    def lookup_allowed(self, lookup, value, request=None):
        # Limit direct URL filters too, including on excluded secrets like device tokens.
        if lookup in self.related_lookups:
            return True
        return any(
            lookup == key or lookup.startswith(f"{key}__") for key in self.list_filter
        ) and super().lookup_allowed(lookup, value, request)

    def formfield_for_foreignkey(self, db_field, request, **kwargs):
        if db_field.related_model is City:
            kwargs["queryset"] = City.objects.only("code", "name").order_by("name")
        field = super().formfield_for_foreignkey(db_field, request, **kwargs)
        if db_field.related_model is City:
            field.label_from_instance = lambda city: city.name
        return field

    def get_fields(self, request, obj=None):
        if obj and self.view_fields and not self.has_change_permission(request, obj):
            return self.view_fields
        return super().get_fields(request, obj)

    def get_form(self, request, obj=None, **kwargs):
        form = super().get_form(request, obj, **kwargs)
        for name in self.fixed_on_change:
            if name in form.base_fields:
                field = form.base_fields[name]
                if obj:
                    field.disabled = True
                elif name in self.autocomplete_fields and request.GET.get(name):
                    parent = self.admin_site.get_model_admin(field.queryset.model)
                    if not parent.has_view_permission(request):
                        raise PermissionDenied
                    try:
                        field.initial = field.clean(request.GET[name]).pk
                    except (ValidationError, OverflowError) as exc:
                        raise Http404 from exc
                    field.disabled = True
                if field.disabled and name in self.autocomplete_fields:
                    field.widget.can_add_related = field.widget.can_change_related = False
        return form

    def get_changeform_initial_data(self, request):
        # Only prefill related records. Never accept consent or a delivery state from a link.
        return {
            key: request.GET[key]
            for key in self.fixed_on_change
            if key in self.autocomplete_fields and key in request.GET
        }

    def get_object(self, request, object_id, from_field=None):
        # Serialize form submissions with background checks and outbox workers.
        obj = super().get_object(request, object_id, from_field)
        if obj and request.method == "POST":
            if self.model is Vehicle:
                plate_limits.lock_account(obj.user)
            if self.model in (Block, PublicViolation):
                # Imports always lock the city before touching individual rows.
                City.objects.select_for_update().only("code").get(pk=obj.city_id)
            return (
                self.get_queryset(request).select_for_update(of=("self",)).filter(pk=obj.pk).first()
            )
        return obj


@admin.register(City)
class CityAdmin(RunActions, RelatedRecords, RecordAdmin):
    related_records = ((Block, "city__code__exact"), (PublicViolation, "city__code__exact"))
    list_display = (
        "code",
        "coverage_end",
        "last_success",
        "last_computation",
        "ticket_status_lookback_days",
        "next_check",
        "failures",
    )
    form = CityForm
    fixed_on_change = ("code",)
    readonly_fields = (
        "state",
        "coverage_start",
        "coverage_end",
        "weeks",
        "generated_at",
        "revision",
        "summary",
        "last_success",
        "failures",
        "import_status",
        "recompute_requested_at",
        "recompute_queued_at",
        "recomputed_at",
    )

    @admin.display(description="Last computation", ordering="recomputed_at", empty_value="—")
    def last_computation(self, obj):
        return obj.recomputed_at

    def has_add_permission(self, request):
        return super().has_add_permission(request) and request.user.has_perm("core.add_block")

    def can_replace(self, request):
        return request.user.has_perms(("core.add_block", "core.change_block", "core.delete_block"))

    def get_fields(self, request, obj=None):
        if not obj:
            return ("code", "map_file", "next_check")
        fields = ("code", "name", "timezone", "next_check", "ticket_status_lookback_days")
        if self.can_replace(request) and self.has_change_permission(request, obj):
            fields += ("map_file",)
        return (*fields, *self.readonly_fields)

    def get_form(self, request, obj=None, **kwargs):
        form = super().get_form(request, obj, **kwargs)
        form.can_replace = self.can_replace(request)
        return form

    def save_model(self, request, obj, form, change):
        form.save_city(obj)

    def get_deleted_objects(self, objs, request):
        # Avoid materializing millions of protected municipal tickets for the preview.
        if PublicViolation.objects.filter(city__in=objs).exists():
            return [], {}, set(), ["This city has public violations in the archive."]
        return super().get_deleted_objects(objs, request)

    def get_queryset(self, request):
        return super().get_queryset(request).defer("snapshot", "archive_state", "atlas")


@admin.register(Block)
class BlockAdmin(RecordAdmin):
    form = BlockForm
    fixed_on_change = ("city",)
    fields = ("city", "street", "block_data")
    view_fields = ("city", "street", "number", "key", "tickets", "geometry", "slots", "map_details")
    list_display = ("street", "number", "city_id", "tickets", "key")
    list_filter = ("city",)
    search_fields = ("street", "key", "number__exact")
    ordering = ("city_id", "street", "number")

    def save_model(self, request, obj, form, change):
        super().save_model(request, obj, form, change)
        change_map(obj.city, form.snapshot, form.old, obj, form.cleaned_data["block_data"])

    def get_deleted_objects(self, objs, request):
        if not Block.objects.filter(city_id=objs[0].city_id).exclude(pk=objs[0].pk).exists():
            return [], {}, set(), ["A published city needs at least one street block."]
        return super().get_deleted_objects(objs, request)

    def delete_model(self, request, obj):
        change_map(obj.city, json.loads(legacy(obj.city)), old=obj)
        super().delete_model(request, obj)


@admin.register(PublicViolation)
class PublicViolationAdmin(RecordAdmin):
    change_list_template = "admin/core/public_violations.html"
    form = ViolationForm
    fixed_on_change = ("city",)
    readonly_fields = ("ticket_number", "issued_on", "status", "first_seen", "updated_at")
    fields = ("city", "feature", "in_feed", *readonly_fields)
    list_display = ("ticket_number", "city_id", "issued_on", "status", "in_feed", "updated_at")
    list_filter = ("city", "in_feed", "issued_on", "status")
    search_fields = ("ticket_number",)
    ordering = ("-issued_on", "-id")

    def changelist_view(self, request, extra_context=None):
        context = dict(extra_context or {})
        city_admin = self.admin_site.get_model_admin(City)
        if city_admin.has_view_permission(request):
            # Use the small city table, never a second count of the whole archive.
            pending = city_admin.get_queryset(request).filter(
                Q(admin_requested_at__isnull=False)
                | Q(lease__isnull=False)
                | Q(archive_state__pending=True),
                pk__in=IMPORTERS.keys() - {denver.CODE},
            )
            if code := request.GET.get("city__code__exact"):
                pending = pending.filter(pk=code)
            context["pending_imports"] = pending.order_by("name").values_list("name", flat=True)
        return super().changelist_view(request, context)

    def get_queryset(self, request):
        return super().get_queryset(request).defer("feature")

    def save_model(self, request, obj, form, change):
        save_violation(obj)
        days = {obj.issued_on}
        if change:
            days.add(form.previous_day)
        refresh_archive(obj.city, days)

    def delete_model(self, request, obj):
        pk = obj.pk
        super().delete_model(request, obj)
        with connection.cursor() as cursor:
            cursor.execute("DELETE FROM core_violationkey WHERE id=%s", [pk])
        refresh_archive(obj.city, {obj.issued_on})


@admin.register(DriverSettings)
class DriverSettingsAdmin(RecordAdmin):
    form = DriverSettingsForm
    list_display = ("user", "updated_at")
    list_select_related = ("user",)
    search_fields = ("user__email",)
    related_lookups = ("user_id",)
    fixed_on_change = autocomplete_fields = ("user",)
    readonly_fields = ("updated_at",)
    view_fields = ("user", "updated_at")
    fields = ("user", "profile", "updated_at")


@admin.register(GarageCar)
class GarageCarAdmin(RecordAdmin):
    form = GarageCarForm
    list_display = ("plate", "state", "license_type", "name", "user", "updated_at")
    list_select_related = ("user",)
    search_fields = ("plate", "user__email", "name")
    related_lookups = ("user_id",)
    fixed_on_change = autocomplete_fields = ("user",)
    readonly_fields = ("updated_at", "revision")
    view_fields = ("user", "name", "plate", "state", "license_type", *readonly_fields)
    fields = (*view_fields, "reset_history")


@admin.register(Stay)
class StayAdmin(RecordAdmin):
    form = StayForm
    autocomplete_fields = ("user",)
    fixed_on_change = ("user",)
    related_lookups = ("user_id",)
    readonly_fields = ("saved_at",)
    list_display = (
        "start",
        "user",
        "city_id",
        "block_key",
        "hours",
        "current",
        "left_at",
        "location_source",
    )
    list_select_related = ("user",)
    list_filter = ("city", "location_source", "start")
    search_fields = ("user__email", "block_key", "client_id")


class TicketParserReview(admin.SimpleListFilter):
    """Sentry carries only the signal name. Resolve the recent example locally."""

    title = "Ticket parser review (24 hours)"
    parameter_name = "parser_review"

    def lookups(self, request, model_admin):
        if not request.user.has_perms(("core.view_vehicle", "core.view_ticket")):
            return []
        choices = list(COLORADO_REVIEW.items())
        for city, code in REVIEW_CITIES.items():
            if city in AWAITING_VERIFICATION and code in CHECKERS:
                choices.append((f"{city}_TICKET_PARSE_SUCCESS", f"{city} · First parsed result"))
                choices.append((f"{city}_TICKET_PARSE_FAILED", f"{city} · Unverified result"))
                if city == "NYC":
                    choices.append(("NYC_UNKNOWN_VIOLATION", "NYC · Unknown violation"))
        return choices

    def queryset(self, request, queryset):
        signal = self.value()
        if not signal:
            return queryset
        if signal not in dict(self.lookup_choices):
            return queryset.none()
        candidate = cache.get(review_key(signal))
        if not candidate:
            return queryset.none()
        pk, confirmed = candidate
        match = queryset.filter(pk=pk, confirmed_at=confirmed, user__is_active=True)
        if signal in COLORADO_REVIEW:
            return match.filter(state="CO") if signal == CO_ADDED else match
        return match.filter(city_id=REVIEW_CITIES[signal.partition("_")[0]])


@admin.register(Vehicle)
class VehicleAdmin(RunActions, RelatedRecords, RecordAdmin):
    form = VehicleForm
    fixed_on_change = ("user",)
    autocomplete_fields = ("user",)
    registration_fields = (
        "user",
        "city",
        "plate",
        "state",
        "license_type",
        "notifications_enabled",
    )
    readonly_fields = (
        "id",
        "confirmed_at",
        "last_success",
        "source_updated_at",
        "next_check",
        "failures",
    )
    view_fields = (*registration_fields, *readonly_fields)
    related_records = ((Ticket, "vehicle_id"),)
    related_lookups = ("user_id",)
    list_display = (
        "plate",
        "state",
        "city_id",
        "user",
        "license_type",
        "notifications_enabled",
        "last_success",
        "next_check",
        "failures",
    )
    list_select_related = ("user",)
    list_filter = ("city", "state", "confirmed_at", TicketParserReview)
    search_fields = ("plate", "user__email", "id")

    def lookup_allowed(self, lookup, value, request=None):
        # Only accept the exact choices visible to this staff member, even for
        # a manually entered filter URL. Keep the field allowlist for all others.
        if lookup == TicketParserReview.parameter_name:
            return request is not None and value in dict(
                TicketParserReview(request, {}, self.model, self).lookup_choices
            )
        return super().lookup_allowed(lookup, value, request)

    def get_fieldsets(self, request, obj=None):
        if obj and not self.has_change_permission(request, obj):
            return super().get_fieldsets(request, obj)
        sections = [(None, {"fields": (*self.registration_fields, "confirmed")})]
        if obj:
            sections.append(
                ("Check history", {"fields": self.readonly_fields, "classes": ("collapse",)})
            )
        return sections

    def save_model(self, request, obj, form, change):
        if form.reset_monitor:
            # Never attach a previous registration's history or API grants to a new plate.
            tickets = obj.ticket_set.all()
            if self.get_deleted_objects(tickets, request)[2]:
                raise PermissionDenied
            tickets.delete()
            clear_vehicle_results(obj)
            obj.requestedcheck_set.update(vehicle=None)
            obj.developerkey_set.clear()
            obj.agentgrant_set.clear()
            obj.webhook_set.clear()
            obj.hookdelivery_set.all().delete()
            obj.lease = obj.last_success = obj.source_updated_at = obj.admin_requested_at = None
            obj.next_check = obj.confirmed_at = timezone.now()
            obj.failures = 0
        rows = registration_rows(obj.user, obj.plate, obj.state)
        new_registration = False
        if not change or form.reset_monitor:
            others = rows.exclude(pk=obj.pk)
            new_registration = obj.state == "CO" and not others.exists()
            history = enrollment_history(others, city=obj.city_id)
            obj.considered_cities = history["considered_cities"]
            obj.pending_nyc_type = history["pending_nyc_type"]
            existing = others.values_list("notifications_enabled", flat=True).first()
            if existing is not None:
                obj.notifications_enabled = existing
        super().save_model(request, obj, form, change)
        if new_registration:
            colorado_review(obj, CO_ADDED)
        if change and not form.reset_monitor and "notifications_enabled" in form.changed_data:
            set_notifications(rows, obj.notifications_enabled)

    def _response_post_save(self, request, obj):
        if request.GET.get("user") == str(obj.user_id) and request.user.has_perm("core.view_user"):
            return HttpResponseRedirect(reverse("admin:core_user_change", args=[obj.user_id]))
        return super()._response_post_save(request, obj)

    def response_delete(self, request, obj_display, obj_id):
        response = super().response_delete(request, obj_display, obj_id)
        user = request.GET.get("user", "")
        if user.isdecimal() and request.user.has_perm("core.view_user"):
            return HttpResponseRedirect(reverse("admin:core_user_change", args=[user]))
        return response


class SubmissionAdmin(RecordAdmin):
    """Only the workflow fields may be edited. Keep private details off list pages."""

    readonly_fields = ("reference", "submitted_at", "updated_at", "email", "message")
    search_fields = ("reference",)
    search_help_text = "Search by the reference shown after submission."
    list_filter = ("status", "submitted_at")
    list_per_page = 25

    def has_add_permission(self, request):
        return False


@admin.register(ContactInquiry)
class ContactInquiryAdmin(SubmissionAdmin):
    list_display = ("reference", "status", "topic", "submitted_at", "updated_at")
    list_filter = ("topic", *SubmissionAdmin.list_filter)
    readonly_fields = (*SubmissionAdmin.readonly_fields, "topic")
    fields = (
        "reference",
        "submitted_at",
        "topic",
        "message",
        "email",
        "status",
        "internal_notes",
        "updated_at",
    )


@admin.register(AbuseReport)
class AbuseReportAdmin(SubmissionAdmin):
    list_display = ("reference", "status", "category", "ongoing", "submitted_at", "updated_at")
    list_filter = ("category", "ongoing", *SubmissionAdmin.list_filter)
    readonly_fields = (*SubmissionAdmin.readonly_fields, "category", "ongoing", "plate", "state")
    fields = (
        "reference",
        "submitted_at",
        "category",
        "ongoing",
        "message",
        "plate",
        "state",
        "email",
        "status",
        "internal_notes",
        "updated_at",
    )


@admin.register(PlateReview)
class PlateReviewAdmin(RecordAdmin):
    list_display = (
        "user",
        "reason",
        "flagged_at",
        "additions",
        "stops",
        "distinct_added",
        "distinct_checked",
        "reviewed_at",
    )
    list_select_related = ("user",)
    list_filter = ("reason", "reviewed_at")
    search_fields = ("user__email",)
    actions = ("mark_reviewed",)

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False

    def has_review_permission(self, request):
        return request.user.has_perm("core.change_platereview")

    @admin.action(permissions=["review"], description="Mark selected flags as reviewed")
    def mark_reviewed(self, request, queryset):
        changed = queryset.filter(reviewed_at__isnull=True).update(reviewed_at=timezone.now())
        self.message_user(request, f"Marked {changed} flag(s) as reviewed.")


@admin.register(Ticket)
class TicketAdmin(RelatedRecords, RecordAdmin):
    form = TicketForm
    fixed_on_change = ("vehicle",)
    autocomplete_fields = ("vehicle",)
    related_records = ((Notification, "ticket_id"),)
    related_lookups = ("vehicle__user_id", "vehicle_id")
    list_display = ("number", "vehicle", "vehicle__user", "status", "balance", "updated_at")
    list_select_related = ("vehicle__user",)
    list_filter = ("vehicle__city", "updated_at")
    search_fields = ("number", "vehicle__plate", "vehicle__user__email")
    fields = (
        "vehicle",
        "number",
        "ticket_status",
        "balance_cents",
        "description",
        "details",
        "updated_at",
    )
    view_fields = ("number", "vehicle", "status", "balance", "updated_at", "details")
    readonly_fields = ("status", "balance", "updated_at")

    @admin.display
    def status(self, obj):
        return obj.details.get("status") if obj.pk else None

    @admin.display
    def balance(self, obj):
        cents = obj.details.get("balance_cents") if obj.pk else None
        return f"${cents / 100:,.2f}" if cents is not None else None


@admin.register(Notification)
class NotificationAdmin(RecordAdmin):
    form = NotificationForm
    fixed_on_change = ("ticket",)
    autocomplete_fields = ("ticket",)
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
@method_decorator(sensitive_post_parameters("registration"), name="changeform_view")
class PushDeviceAdmin(RecordAdmin):
    related_lookups = ("session__user_id",)
    list_display = ("id", "owner", "platform", "updated_at", "expires")
    list_filter = ("platform", "updated_at")
    search_fields = ("session__user__email",)
    form = DeviceForm
    view_fields = ("id", "owner", "platform", "updated_at", "expires")
    fields = (*view_fields, "registration")
    readonly_fields = ("id", "owner", "updated_at", "expires")

    def has_add_permission(self, request):
        return super().has_add_permission(request) and self.admin_site.get_model_admin(
            User
        ).has_view_permission(request)

    def add_view(self, request, form_url="", extra_context=None):
        if (
            request.method == "GET"
            and self.has_add_permission(request)
            and not request.GET.get("user")
        ):
            self.message_user(request, "Choose an account, then select Add push device.")
            return HttpResponseRedirect(reverse("admin:core_user_changelist"))
        return super().add_view(request, form_url, extra_context)

    def get_fields(self, request, obj=None):
        if not obj:
            return ("active_session", "platform", "registration")
        return super().get_fields(request, obj)

    def get_form(self, request, obj=None, **kwargs):
        form = super().get_form(request, obj, **kwargs)
        form.owner_id = request.GET.get("user", "")
        return form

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
class DeliveryAdmin(RecordAdmin):
    related_lookups = ("user_id",)
    list_display = ("created_at", "user", "event", "channel", "state", "attempts", "due")
    list_select_related = ("user", "device")
    list_filter = ("state", "event", "created_at")
    search_fields = ("id", "user__email", "notification__ticket__number")
    form = DeliveryForm
    autocomplete_fields = ("user", "notification", "device")
    fixed_on_change = ("user",)
    readonly_fields = ("id", "created_at", "channel")
    fields = (
        "user",
        "event",
        "notification",
        "device",
        "state",
        "due",
        "attempts",
        "id",
        "created_at",
    )
    view_fields = (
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

    def has_change_permission(self, request, obj=None):
        # Only the corresponding account flow can issue or replace one-time codes.
        return super().has_change_permission(request, obj) and not (
            obj and (obj.challenge_id or obj.verification_id)
        )

    @admin.display
    def channel(self, obj):
        return obj.device.get_platform_display() if obj.device_id else "Email"


@admin.register(TaskRun)
class TaskRunAdmin(RecordAdmin):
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
    form = TaskRunForm
    readonly_fields = ("duration",)
    fields = (
        "task_id",
        "task",
        "state",
        "queue",
        "worker",
        "started_at",
        "finished_at",
        "duration",
        "summary",
        "error_type",
    )
    view_fields = (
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
        if end and obj.started_at:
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
