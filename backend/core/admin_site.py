"""Staff navigation and aggregate reports in the Django admin."""

from datetime import UTC, date, datetime, time, timedelta
from urllib.parse import urlencode

from django.contrib.admin import AdminSite
from django.contrib.auth.models import Group
from django.db.models import Count
from django.db.models.functions import TruncDate
from django.template.response import TemplateResponse
from django.urls import path
from django.utils.timezone import now as utc_now

from . import analytics_reports
from .analytics_reports import PERIODS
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
from .providers import CHECKERS

NAVIGATION = {
    "Accounts": (User, Group, DriverSettings, GarageCar, Vehicle, Stay, Ticket),
    "Support": (ContactInquiry, AbuseReport, PlateReview),
    "City data": (City, Block, PublicViolation),
    "Operations": (Notification, PushDevice, Delivery, TaskRun),
}
TOTALS = (User, Vehicle, Stay, Ticket)
QUEUES = (
    (ContactInquiry, "New contact inquiries", {"status__exact": ContactInquiry.Status.NEW}),
    (AbuseReport, "New abuse reports", {"status__exact": AbuseReport.Status.NEW}),
    (PlateReview, "Unreviewed plates", {"reviewed_at__isnull": True}),
)


class CurbWatchAdminSite(AdminSite):
    site_header = site_title = "CurbWatch Admin"
    index_title = "Overview"
    index_template = "admin/core/index.html"

    def each_context(self, request):
        context = super().each_context(request)
        items = {m["model"]: m for app in context["available_apps"] for m in app["models"]}
        for model, item in items.items():
            item["singular"] = model._meta.verbose_name
        sections = {}
        for label, models in NAVIGATION.items():
            links = [items.pop(model) for model in models if model in items]
            if links:
                sections[label] = links
        if items:
            sections["Other"] = list(items.values())
        context["navigation"] = sections
        context["can_view_analytics"] = analytics_reports.can_view(request.user)
        return context

    def get_urls(self):
        return [
            path("analytics/", self.admin_view(self.analytics), name="analytics"),
            *super().get_urls(),
        ]

    def analytics(self, request):
        report = analytics_reports.summary(
            staff=request.user, days=report_days(request), now=utc_now()
        )
        request.current_app = self.name
        return TemplateResponse(
            request,
            "admin/core/analytics.html",
            {
                **self.each_context(request),
                "title": "Event analytics",
                "analytics": report,
                "chart": event_chart(report),
            },
        )

    def index(self, request, extra_context=None):
        response = super().index(request, extra_context)
        context = response.context_data
        # Use the same model permissions, URLs and querysets as the admin lists.
        # In particular, permission to add a record doesn't confer read access.
        visible = {
            item["model"]: item
            for app in context["app_list"]
            for item in app["models"]
            if item["admin_url"] and item["perms"]["view"]
        }
        records = {
            model: self.get_model_admin(model).get_queryset(request).order_by() for model in visible
        }
        now = utc_now()
        days = report_days(request)
        context["totals"] = [
            {**visible[model], "count": overview_count(records[model])}
            for model in TOTALS
            if model in visible
        ]
        context["queues"] = [
            {
                "name": name,
                "icon": model._meta.model_name,
                "url": f"{visible[model]['admin_url']}?{urlencode(filters)}",
                "count": records[model].filter(**filters).count(),
            }
            for model, name, filters in QUEUES
            if model in visible
        ]
        context["activity"] = activity(records, days, now)
        if TaskRun in visible:
            context["runs"] = run_summary(records[TaskRun], visible[TaskRun]["admin_url"], now)

        # Keep the staff member's history useful without copying private object
        # descriptions (e.g. plates and addresses) onto the overview.
        entries = context["log_entries"].filter(user=request.user)[:10]
        context["recent_actions"] = [
            entry
            for entry in entries
            if entry.content_type and entry.content_type.model_class() in visible
        ]
        return response


def report_days(request):
    return next((n for n in PERIODS if str(n) == request.GET.get("days")), 14)


def overview_count(records):
    if records.model is Vehicle:
        # Enrollment normalizes plates. Multiple cities and accounts can monitor one registration.
        records = (
            records.filter(user__is_active=True, city_id__in=CHECKERS)
            .values("state", "plate")
            .distinct()
        )
    return records.count()


def chart_ticks(peak):
    # Scale the plot to a whole number of evenly spaced, integer grid lines.
    unit = 10 ** max(0, len(str(peak)) - 2)
    step = next(unit * n for n in (1, 2, 5, 10, 20) if unit * n * 8 >= peak)
    top = max(4, (peak + step - 1) // step) * step
    return range(top, -1, -step)


def activity(records, days, now):
    start = datetime.combine(now.date() - timedelta(days=days - 1), time.min, UTC)
    dates = [(start + timedelta(days=i)).date() for i in range(days)]
    series = []
    for model, field in ((Stay, "start"), (Notification, "created_at")):
        if model not in records:
            continue
        counts = dict(
            records[model]
            .filter(**{f"{field}__gte": start, f"{field}__lte": now})
            .values_list(TruncDate(field, tzinfo=UTC))
            .annotate(count=Count("*"))
        )
        series.append(
            {
                "key": model._meta.model_name,
                "name": model._meta.verbose_name_plural.capitalize(),
                "values": [counts.get(day, 0) for day in dates],
            }
        )
    if not series:
        return None

    peak = max(max(line["values"]) for line in series)
    ticks = chart_ticks(peak)
    top = ticks[0]
    for line in series:
        line["heights"] = [f"{100 - 100 * count / top:.3f}" for count in line["values"]]
        line["points"] = " ".join(f"{i},{y}" for i, y in enumerate(line["heights"]))
    return {
        "periods": PERIODS,
        "days": days,
        "series": series,
        "rows": list(zip(dates, *[line["values"] for line in series], strict=True)),
        "ticks": ticks,
        "peak": peak,
    }


def bars(rows, labels, field="value"):
    maximum = max((row[field] for row in rows), default=0)
    return [
        {
            **row,
            "label": labels.get(row["key"], row["key"].replace("_", " ").capitalize()),
            "width": f"{100 * row[field] / maximum:.2f}" if maximum else "0",
        }
        for row in rows
    ]


def event_chart(report):
    """Adapt the aggregate report for display without filling in missing observations."""
    dates = [date.fromisoformat(d) for d in report["dates"]]
    series = report["series"]
    daily = series["active_1d"]["values"]
    coverage = date.fromisoformat(report["coverage_from"]) if report["coverage_from"] else None
    peak = max(max(n or 0 for n in daily), max(row["signups"] for row in report["daily"]))
    ticks = chart_ticks(peak)
    rows = []
    for i, day in enumerate(dates):
        cells = [
            {
                "value": series[f"active_{size}d"]["values"][i],
                "state": series[f"active_{size}d"]["states"][i],
                "short": coverage and day >= coverage and (day - coverage).days + 1 < size,
            }
            for size in analytics_reports.WINDOWS
        ]
        rows.append(
            {
                "day": day,
                "cells": cells,
                **report["daily"][i],
                "signup_height": f"{100 * report['daily'][i]['signups'] / ticks[0]:.2f}",
                "height": f"{100 * daily[i] / ticks[0]:.2f}" if daily[i] is not None else None,
            }
        )

    groups = report["breakdowns"]
    event_rows = groups["events_by_name"]["rows"]
    chart = {
        "days": len(dates),
        "periods": PERIODS,
        "coverage_from": coverage,
        "through": datetime.fromisoformat(report["through"]),
        "provisional": date.fromisoformat(report["provisional_from"]),
        "metrics": [
            ("New accounts", "user-add", "vehicle", report["totals"]["signups"]),
            ("Active accounts", "group", "user", report["totals"]["active"]),
            ("Session starts", "calendar", "stay", report["totals"]["starts"]),
            ("Client events", "chart", "ticket", report["totals"]["events"]),
        ],
        "rows": rows,
        "ticks": ticks,
        "peak": peak,
        "latest": list(
            zip(
                ("Today", "Last 7 days", "Last 30 days"),
                ("user", "group", "calendar"),
                rows[-1]["cells"],
                strict=True,
            )
        ),
        "events": bars(event_rows, {"pwa_installed": "PWA installed"}, "events"),
        "platforms": bars(
            groups["active_by_surface"]["rows"],
            {
                "ios": "iOS",
                "web": "Browser",
                "pwa": "Installed PWA",
            },
        ),
    }
    if "activity_by_city" in groups:
        city_rows = groups["activity_by_city"]["rows"]
        labels = dict(
            City.objects.filter(pk__in=[r["key"] for r in city_rows]).values_list("pk", "name")
        )
        # A device can use a bundled city before its first local import.
        for row in city_rows:
            code = row["key"]
            if code not in labels:
                _, state, place = code.split("-", 2)
                labels[code] = f"{place.replace('-', ' ').title()}, {state.upper()}"
        chart["cities"] = bars(city_rows, labels)
    if parking := report["funnels"].get("parking"):
        chart["parking"] = bars(
            parking["steps"],
            {
                "opened": "Session started",
                "selected": "Street selected",
                "viewed": "Activity viewed",
                "parked": "Parking chosen",
            },
        )
        chart["cohort_start"] = date.fromisoformat(parking["cohort_start"])
        chart["cohort_end"] = date.fromisoformat(parking["cohort_end"])
    return chart


def run_summary(records, url, now):
    window = {"started_at__gte": now - timedelta(hours=24), "started_at__lt": now}
    counts = dict(records.filter(**window).values_list("state").annotate(count=Count("*")))
    total = sum(counts.values())
    segments = []
    offset = 0
    labels = dict(TaskRun.State.choices)
    for state, count in sorted(counts.items(), key=lambda pair: (-pair[1], pair[0])):
        segments.append(
            {
                "state": state,
                "label": labels.get(state, state),
                "count": count,
                "length": f"{100 * count / total:.5f}",
                "offset": f"{-100 * offset / total:.5f}",
                "url": f"{url}?{urlencode(dict(window, state__exact=state))}",
            }
        )
        offset += count
    return {"total": total, "segments": segments, "url": url}
