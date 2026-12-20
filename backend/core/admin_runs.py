"""One-off work for the regular dispatcher. No provider or broker I/O in admin."""

from django.contrib import admin, messages
from django.contrib.admin.models import CHANGE, LogEntry
from django.contrib.contenttypes.models import ContentType
from django.core.exceptions import PermissionDenied
from django.db import transaction
from django.db.models import Count, Exists, OuterRef
from django.db.models.functions import Least
from django.http import HttpResponseRedirect
from django.shortcuts import get_object_or_404
from django.template.response import TemplateResponse
from django.urls import path, reverse
from django.utils import timezone
from django.utils.decorators import method_decorator
from django.utils.html import format_html, format_html_join
from django.views.decorators.http import require_http_methods

from .models import Block, City, User, Vehicle
from .providers import CHECKERS, IMPORTERS, STREET_MAPS, denver, washington_dc

# Per-registration monitoring alone supplies no municipal history to rebuild.
MONITORING_ONLY = CHECKERS.keys() - IMPORTERS.keys() - STREET_MAPS.keys()

ALL_CITY_ACTIONS = {
    "recompute": "Recompute blocks",
    "full": "Run all imports",
    "plates": "Check plates",
}


def run_targets(operation, codes):
    codes = set(codes)
    if operation == "recompute":
        return City.objects.filter(
            Exists(Block.objects.filter(city_id=OuterRef("pk"))),
            pk__in=codes - MONITORING_ONLY,
            recompute_requested_at__isnull=True,
        )
    if operation == "full":
        targets = City.objects.filter(pk__in=codes & (IMPORTERS.keys() | STREET_MAPS.keys()))
    else:
        targets = Vehicle.objects.filter(
            city_id__in=codes & CHECKERS.keys(),
            user_id__in=User.objects.filter(is_active=True).values("pk"),
        )
    # Keep lease and enrollment predicates on the UPDATE so a worker claim
    # or a change in registration cannot be overwritten after confirmation.
    return targets.filter(lease__isnull=True, admin_requested_at__isnull=True)


class RunActions:
    change_list_template = "admin/core/run_list.html"

    def get_urls(self):
        key = "slug" if self.model is City else "uuid"
        urls = [
            path(
                f"<{key}:object_id>/run/<slug:operation>/",
                self.admin_site.admin_view(self.run_view),
                name=f"core_{self.opts.model_name}_run",
            ),
            *super().get_urls(),
        ]

        if self.model is City:
            urls.insert(
                0,
                path(
                    "run-all/<slug:operation>/",
                    self.admin_site.admin_view(self.run_all_view),
                    name="core_city_run_all",
                ),
            )
        return urls

    def changelist_view(self, request, extra_context=None):
        if self.model is City and "_popup" not in request.GET:
            actions = {key: ALL_CITY_ACTIONS[key] for key in self.run_choices(request, None)}
            extra_context = {**(extra_context or {}), "all_city_actions": actions}
        return super().changelist_view(request, extra_context)

    def run_choices(self, request, obj):
        if not self.has_change_permission(request, obj):
            return {}
        choices = {}
        if self.model is City and request.user.has_perm("core.change_block"):
            choices["recompute"] = "Recompute all blocks"
        if (
            self.model is City
            and self.can_replace(request)
            and request.user.has_perms(("core.add_publicviolation", "core.change_publicviolation"))
        ):
            choices["full"] = "Run full import"
        if (self.model is City or obj.city_id in CHECKERS) and request.user.has_perm(
            "core.change_vehicle"
        ):
            choices["plates"] = "Check all plates" if self.model is City else "Check plate"
        if self.model is City and obj is not None and obj.pk in MONITORING_ONLY:
            choices.pop("full", None)
            choices.pop("recompute", None)
        return choices

    def run_links(self, request, obj):
        for operation, label in self.run_choices(request, obj).items():
            url = reverse(f"admin:core_{self.opts.model_name}_run", args=[obj.pk, operation])
            if obj.admin_requested_at and self.model is Vehicle:
                label = "Check pending"
            if operation == "recompute" and obj.recompute_requested_at:
                label = "Recompute pending"
            yield url, label

    def get_list_display(self, request):
        columns = super().get_list_display(request)
        if not self.has_change_permission(request) or "_popup" in request.GET:
            return columns

        @admin.display(description="Run")
        def run_buttons(obj):
            links = format_html_join(
                " ", '<a class="button" href="{}">{}</a>', self.run_links(request, obj)
            )
            if self.model is City and obj.admin_requested_at:
                return format_html("{}<br><small>Full import pending</small>", links)
            return links or "—"

        position = columns.index("code" if self.model is City else "city_id") + 1
        return (*columns[:position], run_buttons, *columns[position:])

    def render_change_form(self, request, context, add=False, change=False, form_url="", obj=None):
        if change and obj:
            context["run_links"] = self.run_links(request, obj)
            context["import_pending"] = self.model is City and obj.admin_requested_at is not None
        return super().render_change_form(request, context, add, change, form_url, obj)

    @method_decorator(require_http_methods(["GET", "POST"]))
    def run_all_view(self, request, operation):
        if operation not in self.run_choices(request, None):
            raise PermissionDenied
        url = reverse("admin:core_city_changelist")
        cities = {
            city.pk: city
            for city in self.get_queryset(request).only("code", "name").order_by("pk")
            if operation in self.run_choices(request, city)
        }
        targets = run_targets(operation, cities.keys())
        field = "city_id" if operation == "plates" else "pk"
        if request.method == "POST":
            total = affected = 0
            with transaction.atomic():
                for code, city in cities.items():
                    count, _ = self.queue_run(
                        request, city, operation, targets.filter(**{field: code})
                    )
                    if count:
                        total += count
                        affected += 1
            if affected:
                scope = f"{affected} {'city' if affected == 1 else 'cities'}"
                job = {
                    "recompute": "block recomputation",
                    "full": "full imports",
                    "plates": f"plate checks for {total} active monitor{'s' if total != 1 else ''}",
                }[operation]
                self.message_user(request, f"Queued {job} across {scope}.", messages.SUCCESS)
            else:
                self.message_user(request, "No new work to queue.", messages.INFO)
            return HttpResponseRedirect(url)

        counts = targets.aggregate(count=Count("pk"), city_count=Count(field, distinct=True))
        label = ALL_CITY_ACTIONS[operation]
        return TemplateResponse(
            request,
            "admin/core/confirm_run.html",
            {
                **self.admin_site.each_context(request),
                "opts": self.opts,
                "title": f"{label} · All cities",
                "operation": operation,
                "label": label,
                "all_cities": True,
                **counts,
                "cancel_url": url,
            },
        )

    @method_decorator(require_http_methods(["GET", "POST"]))
    def run_view(self, request, object_id, operation):
        if not self.has_change_permission(request):
            raise PermissionDenied
        obj = get_object_or_404(self.get_queryset(request), pk=object_id)
        label = self.run_choices(request, obj).get(operation)
        if not label:
            raise PermissionDenied
        url = reverse(f"admin:core_{self.opts.model_name}_change", args=[obj.pk])
        city = (
            obj
            if self.model is City
            else get_object_or_404(City.objects.only("name"), pk=obj.city_id)
        )
        # All cities have the same action URLs. Only queue work a worker can consume.
        targets = run_targets(operation, [city.pk])
        reason = None
        blocks = 0
        if operation == "recompute":
            blocks = Block.objects.filter(city=city).count()
            if not blocks:
                reason = "There are no street blocks to recompute for this agency."
            elif city.recompute_requested_at:
                reason = "A map recomputation is already queued or running."
        elif operation == "full":
            if city.pk not in IMPORTERS and city.pk not in STREET_MAPS:
                reason = "This city has no automatic import source. Upload a public map on the city page."
        else:
            if city.pk not in CHECKERS:
                reason = (
                    "This city has no recurring plate lookup provider. "
                    "Only confirmed city monitors can be checked."
                )
            if self.model is Vehicle:
                targets = targets.filter(pk=obj.pk, confirmed_at=obj.confirmed_at)
        if request.method == "POST":
            if reason:
                self.message_user(request, reason, messages.INFO)
            elif (
                self.model is Vehicle
                and request.POST.get("enrollment") != obj.confirmed_at.isoformat()
            ):
                self.message_user(
                    request, "Registration changed. Review it before checking.", messages.WARNING
                )
            else:
                count, message = self.queue_run(request, obj, operation, targets)
                self.message_user(request, message, messages.SUCCESS if count else messages.INFO)
            return HttpResponseRedirect(url)
        return TemplateResponse(
            request,
            "admin/core/confirm_run.html",
            {
                **self.admin_site.each_context(request),
                "opts": self.opts,
                "title": f"{label} · {city.name}",
                "operation": operation,
                "label": label,
                "vehicle": obj if self.model is Vehicle else None,
                "paid_provider": city.pk == washington_dc.CODE,
                "reason": reason,
                "blocks": blocks,
                "streets_only": city.pk in STREET_MAPS,
                "citywide": city.pk == denver.CODE,
                "count": 0 if reason else targets.count(),
                "cancel_url": url,
            },
        )

    @transaction.atomic(savepoint=False)
    def queue_run(self, request, obj, operation, targets):
        now = timezone.now()
        if operation == "recompute":
            count = targets.update(recompute_requested_at=now, recompute_queued_at=None)
        else:
            count = targets.update(admin_requested_at=now, next_check=Least("next_check", now))
        if not count:
            return 0, {
                "recompute": "A map recomputation is already queued or running.",
                "full": "An import is already queued or running.",
                "plates": "No eligible monitors. Checks already queued or running are skipped.",
            }[operation]
        if operation == "recompute":
            message = f"Queued recomputation of all street blocks in {obj.name}."
        elif operation == "full":
            message = f"Queued a full public import for {obj.name}."
        elif self.model is City:
            message = f"Queued plate checks for {count} active monitor{'s' if count != 1 else ''} in {obj.name}."
        else:
            message = "Queued a plate check for this monitor."
        # The default vehicle representation includes the plate and account.
        LogEntry.objects.create(
            user=request.user,
            content_type=ContentType.objects.get_for_model(obj),
            object_id=str(obj.pk),
            object_repr=obj.code if self.model is City else f"Monitored vehicle · {obj.city_id}",
            action_flag=CHANGE,
            change_message=message,
        )
        return count, message
