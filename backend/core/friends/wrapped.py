"""Rebuild receipts from live permissions and monitored citations on every action."""

import calendar
import json
import uuid
from collections import Counter, defaultdict
from datetime import date, timedelta
from html import escape
from itertools import permutations

from django.db import transaction
from django.http import HttpResponse
from django.shortcuts import get_object_or_404
from django.urls import path
from django.utils import timezone
from django.utils.crypto import salted_hmac
from drf_spectacular.types import OpenApiTypes
from drf_spectacular.utils import extend_schema
from rest_framework import serializers
from rest_framework.exceptions import ValidationError
from rest_framework.negotiation import DefaultContentNegotiation
from rest_framework.response import Response
from rest_framework.utils.mediatypes import media_type_matches

from . import awards, groups, service, sharing, stats
from .group_models import GroupMember
from .models import FriendSelection, FriendSharing, Friendship
from .receipt_models import ReceiptConsent

EXPORT = {(200, "image/svg+xml"): OpenApiTypes.BINARY}


class ReceiptVersion(serializers.Serializer):
    version = serializers.RegexField(
        r"\A[0-9a-f]{64}\Z",
        help_text="Use your own latest preview token. It is bound to the viewer and image.",
    )


class Attribution(ReceiptVersion):
    show_handle = serializers.BooleanField()
    show_percentage = serializers.BooleanField()


class ReceiptContributor(serializers.Serializer):
    handle = serializers.CharField(required=False)
    percentage = serializers.FloatField(required=False)


class ReceiptSummary(serializers.Serializer):
    partial = serializers.BooleanField()
    tickets = serializers.IntegerField(required=False)
    fines_cents = serializers.IntegerField(required=False, allow_null=True)
    payments_cents = serializers.IntegerField(required=False, allow_null=True)
    worst_month = serializers.IntegerField(required=False, allow_null=True)
    longest_streak_days = serializers.IntegerField(required=False, allow_null=True)
    common_category = serializers.CharField(required=False, allow_null=True)
    awards = serializers.ListField(child=serializers.CharField(), required=False)
    contributors = ReceiptContributor(many=True, required=False)


class ReceiptPreview(ReceiptVersion):
    year = serializers.IntegerField()
    start = serializers.DateField()
    end = serializers.DateField()
    summary = ReceiptSummary()
    svg = serializers.CharField()
    approvals = serializers.IntegerField(required=False)
    required = serializers.IntegerField(required=False)
    approved_by_me = serializers.BooleanField(required=False)
    show_handle = serializers.BooleanField(required=False)
    show_percentage = serializers.BooleanField(required=False)


def _version(*parts):
    # Bind the image to the exact audience without disclosing IDs or revisions.
    content = json.dumps(parts, sort_keys=True, default=str, separators=(",", ":"))
    return salted_hmac("friends-wrapped", content, algorithm="sha256").hexdigest()


def _check(request, version, serializer=ReceiptVersion):
    data = sharing.parse(serializer, request.data)
    if data["version"] != version:
        raise service.Conflict("receipt_changed", "Preview the updated receipt before continuing.")
    return data


def _year(year):
    today = awards.today()
    if not 1900 <= year <= today.year:
        raise ValidationError({"year": "Choose a past or current year since 1900."})
    return date(year, 1, 1), min(today, date(year, 12, 31))


def _money(cents):
    if cents is None:
        return "Unknown"
    return f"${cents // 100:,}.{cents % 100:02d}"


def _image(year, start, end, summary, group):
    """Only text nodes contain variable content. No external assets or scripts."""
    rows = []
    for field, label in (
        ("tickets", "Tickets issued"),
        ("fines_cents", "Fines issued"),
        ("payments_cents", "Reported payments"),
    ):
        if field in summary:
            value = summary[field]
            if field.endswith("_cents"):
                value = _money(value)
            rows.append((label, str(value) if value is not None else "Unknown"))
    if not group:
        month = summary["worst_month"]
        streak = summary["longest_streak_days"]
        category = summary["common_category"]
        rows += [
            ("Most tickets in", calendar.month_name[month] if month else "—"),
            ("Longest clean streak", f"{streak} days" if streak is not None else "Unknown"),
            ("Most common", category.replace("_", " ").title() if category else "—"),
        ]
        for award in summary["awards"]:
            period, _, name = award.partition(" ")
            label = calendar.month_name[int(period)] if period.isdigit() else "Annual"
            rows.append((f"{label} award", (name or period).replace("_", " ").title()))
    for item in summary.get("contributors", []):
        label = "@" + item["handle"] if "handle" in item else "Anonymous"
        value = f"{item['percentage']}% of tickets" if "percentage" in item else "Contributor"
        rows.append((label, value))

    footer = 238 + len(rows) * 58
    height = footer + 105
    title = "Group receipt" if group else "My year in parking"
    note = (
        "Partial records • some totals may be incomplete"
        if summary["partial"]
        else "Monitored records"
    )
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="820" height="{height}" viewBox="0 0 820 {height}">',
        f"<title>CurbWatch Wrapped {year} · {title}</title>",
        '<rect width="100%" height="100%" fill="#edf0f5"/>',
        f'<rect x="22" y="22" width="776" height="{height - 44}" rx="30" fill="#fcfdff"/>',
        '<rect x="22" y="22" width="776" height="166" rx="30" fill="#2066f5"/>',
        '<g font-family="Arial, sans-serif" fill="white">',
        '<text x="60" y="70" font-weight="700" font-size="24">CURBWATCH  /  WRAPPED</text>',
        f'<text x="760" y="137" font-size="62" text-anchor="end" font-weight="700">{year}</text>',
        f'<text x="60" y="135" font-size="44" font-weight="700">{title}</text>',
        f'<text x="60" y="225" fill="#555e6e" font-size="21">{start}  –  {end}</text>',
    ]
    for index, (key, value) in enumerate(rows):
        y = 279 + 58 * index
        size = min(26, 640 // max(1, len(key), len(value)))
        parts.extend(
            (
                f'<text x="60" y="{y}" fill="#555e6e" font-size="{size}">{escape(key)}</text>',
                f'<text x="760" y="{y}" text-anchor="end" fill="#101521" font-size="{size}" font-weight="700">{escape(value)}</text>',
            )
        )
    parts += [
        f'<path d="M60 {footer}h700" stroke="#a3b1c7" stroke-width="2" stroke-dasharray="8 6"/>',
        f'<text x="60" y="{footer + 35}" font-size="19" fill="#175bcd">{note}</text>',
        f'<text x="60" y="{footer + 62}" font-size="18" fill="#555e6e">Selected vehicles · Includes later dismissals · USD</text>',
        "</g></svg>",
    ]
    return "".join(parts)


class ExportNegotiation(DefaultContentNegotiation):
    def get_accept_list(self, request):
        # The success path streams an SVG HttpResponse outside the DRF
        # renderers. Only errors need a renderer, and they are always JSON.
        return [
            "application/json" if media_type_matches(t, "image/svg+xml") else t
            for t in super().get_accept_list(request)
        ]


def _export(preview):
    response = HttpResponse(preview["svg"], content_type="image/svg+xml")
    response["Content-Disposition"] = f'attachment; filename="curbwatch-{preview["year"]}.svg"'
    response["Content-Security-Policy"] = "default-src 'none'; sandbox"
    return response


def _personal(actor, year):
    start, end = _year(year)
    snapshot = stats.snapshot(actor, start, end)
    data = snapshot.data
    monthly = Counter(ticket.day.month for ticket in snapshot.citations.values())
    summary = {
        "tickets": data["counts"]["total"],
        "fines_cents": data["fines"]["total_cents"],
        "payments_cents": data["payments"]["total_cents"],
        "worst_month": min(monthly, key=lambda m: (-monthly[m], m), default=None),
        "longest_streak_days": data["streaks"]["longest_days"],
        "common_category": data["categories"]["top"],
        "awards": awards.annual(actor, year),
        "partial": not all(
            data[key]["complete"]
            for key in ("counts", "fines", "payments", "streaks", "categories")
        ),
    }
    svg = _image(year, start, end, summary, False)
    return dict(
        year=year, start=start, end=end, summary=summary, svg=svg, version=_version(actor, svg)
    )


def _unavailable():
    return service.Conflict(
        "receipt_unavailable",
        "The group needs a common sharing window and metric. Your personal receipt is available.",
    )


def _audience(actor, group_id, year):
    """Serialize with consent, account and membership writes in their normal order."""
    start, end = _year(year)
    _, roster = groups.roster(actor, group_id)
    ids = sorted(m.profile_id for m in roster)
    service._lock_accounts(*ids)
    group, members = groups.roster(actor, group_id, lock=True)
    if len(ids) < 2 or sorted(m.profile_id for m in members) != ids:
        raise _unavailable()
    metrics = {"counts", "fines", "payments"}
    revisions = []
    for member in sorted(members, key=lambda m: m.profile_id):
        revisions.append((member.pk, member.updated_at))
        metrics.intersection_update(member.metrics)
        if not member.history:
            start = max(
                start, timezone.localdate(member.joined_at, awards.ZONE) + timedelta(days=1)
            )

    pairs = Friendship.objects.filter(
        sender_id__in=ids, recipient_id__in=ids, accepted_at__isnull=False
    )
    grants = list(
        FriendSharing.objects.filter(friendship__in=pairs)
        .select_related("friendship")
        .order_by("pk")
    )
    if {(g.owner_id, g.viewer_id) for g in grants} != set(permutations(ids, 2)):
        raise _unavailable()
    for grant in grants:
        revisions.append((grant.friendship_id, grant.owner_id, grant.updated_at))
        metrics.intersection_update(grant.metrics)
        if not grant.history:
            start = max(start, awards.since(grant))

    if not metrics or start > end:
        raise _unavailable()
    selections = list(
        FriendSelection.objects.filter(user_id__in=ids)
        .order_by("user_id", "vehicles__pk")
        .values_list("user_id", "updated_at", "vehicles__pk")
    )
    audience = _version(group.pk, group.revision, year, revisions, selections)
    return members, start, end, metrics, audience


def _group_summary(members, start, end, metrics, consents):
    # Aggregate citation copies privately. No overlap counts or vehicle keys leave this scope.
    snapshots = {m.pk: stats.snapshot(m.profile_id, start, end) for m in members}
    citations = defaultdict(list)
    for snapshot in snapshots.values():
        for key, ticket in snapshot.citations.items():
            citations[key].append(ticket)
    summary = {
        "partial": not all(s.data[key]["complete"] for s in snapshots.values() for key in metrics),
        "contributors": [],
    }
    if "counts" in metrics:
        summary["tickets"] = len(citations)
    for key, field, output in (
        ("fines", "fine", "fines_cents"),
        ("payments", "paid", "payments_cents"),
    ):
        if key not in metrics:
            continue
        known = []
        for copies in citations.values():
            values = {getattr(ticket, field) for ticket in copies} - {None}
            if len(values) == 1:
                known.append(values.pop())
            else:
                summary["partial"] = True
        summary[output] = (
            sum(known) if known or (not citations and not summary["partial"]) else None
        )

    # Splitting even one ticket across people could identify co-owners.
    independent = all(len(copies) == 1 for copies in citations.values())
    for member in members:
        consent = consents.get(member.pk)
        if not consent:
            continue
        item = {}
        if consent.show_handle:
            item["handle"] = member.profile.handle
        if consent.show_percentage and "counts" in metrics and citations and independent:
            count = len(snapshots[member.pk].citations)
            item["percentage"] = round(count * 100 / len(citations), 1)
        if item:
            summary["contributors"].append(item)
    # Roster order, membership IDs and join dates are visible elsewhere.
    # Sort solely on the fields each contributor chose to publish.
    summary["contributors"].sort(key=lambda row: (row.get("handle", ""), row.get("percentage", -1)))
    return summary


def _preview(actor, group_id, year):
    members, start, end, metrics, audience = _audience(actor, group_id, year)
    consents = {
        c.member_id: c
        for c in ReceiptConsent.objects.filter(member__in=members, year=year, audience=audience)
    }
    summary = _group_summary(members, start, end, metrics, consents)
    svg = _image(year, start, end, summary, True)
    revisions = sorted(
        str(c.attribution_revision) for c in consents.values() if c.attribution_revision
    )
    # Each person must see their own preview. An initiator cannot pass
    # around a single token that lets everyone approve an unseen receipt.
    image_id = _version(audience, revisions, svg)
    versions = {m.pk: _version(m.profile_id, image_id) for m in members}
    version = _version(actor, image_id)
    member = next(m for m in members if m.profile_id == actor)
    mine = consents.get(member.pk) or ReceiptConsent(member=member, year=year, audience=audience)
    preview = dict(
        year=year,
        start=start,
        end=end,
        summary=summary,
        svg=svg,
        version=version,
        approvals=sum(c.approved_version == versions[c.member_id] for c in consents.values()),
        required=len(members),
        approved_by_me=mine.approved_version == version,
        show_handle=mine.show_handle,
        show_percentage=mine.show_percentage,
    )
    return preview, mine


def _own_consent(actor, group_id, year):
    # Withdrawal must work even if a peer, or the group owner, becomes
    # inactive. Serialize it with joins, previews, approvals and exports.
    _year(year)
    member = get_object_or_404(
        GroupMember.objects.select_related("group").select_for_update(of=("group",)),
        profile_id=actor,
        group_id=group_id,
        joined_at__isnull=False,
    )
    return ReceiptConsent.objects.filter(member=member, year=year)


class ReceiptActions:
    @extend_schema(responses=ReceiptPreview)
    def wrapped(self, request, year):
        return Response(_personal(request.user.pk, year))

    @extend_schema(request=ReceiptVersion, responses=EXPORT)
    def export_wrapped(self, request, year):
        preview = _personal(request.user.pk, year)
        _check(request, preview["version"])
        return _export(preview)

    @extend_schema(responses=ReceiptPreview)
    @transaction.atomic
    def group_wrapped(self, request, group_id, year):
        preview, _ = _preview(request.user.pk, group_id, year)
        return Response(preview)

    @extend_schema(request=Attribution, responses=ReceiptPreview)
    @transaction.atomic
    def attribute_receipt(self, request, group_id, year):
        preview, mine = _preview(request.user.pk, group_id, year)
        attrs = _check(request, preview["version"], Attribution)
        if attrs["show_percentage"] and not preview["summary"].get("tickets"):
            raise ValidationError({"detail": "Ticket counts are required for percentages."})
        if (attrs["show_handle"], attrs["show_percentage"]) != (
            mine.show_handle,
            mine.show_percentage,
        ):
            ReceiptConsent.objects.update_or_create(
                member=mine.member,
                year=year,
                defaults=dict(
                    audience=mine.audience,
                    show_handle=attrs["show_handle"],
                    show_percentage=attrs["show_percentage"],
                    attribution_revision=uuid.uuid4(),
                    approved_version="",
                ),
            )
            preview, _ = _preview(request.user.pk, group_id, year)
        return Response(preview)

    @extend_schema(request=ReceiptVersion, responses={204: None})
    @transaction.atomic
    def approve_receipt(self, request, group_id, year):
        preview, mine = _preview(request.user.pk, group_id, year)
        _check(request, preview["version"])
        ReceiptConsent.objects.update_or_create(
            member=mine.member,
            year=year,
            defaults=dict(
                audience=mine.audience,
                show_handle=mine.show_handle,
                show_percentage=mine.show_percentage,
                attribution_revision=mine.attribution_revision,
                approved_version=preview["version"],
            ),
        )
        return Response(status=204)

    @extend_schema(request=None, responses={204: None})
    @transaction.atomic
    def withdraw_receipt(self, request, group_id, year):
        _own_consent(request.user.pk, group_id, year).update(approved_version="")
        return Response(status=204)

    @extend_schema(request=None, responses={204: None})
    @transaction.atomic
    def withdraw_attribution(self, request, group_id, year):
        _own_consent(request.user.pk, group_id, year).exclude(
            show_handle=False, show_percentage=False
        ).update(
            show_handle=False,
            show_percentage=False,
            approved_version="",
            attribution_revision=uuid.uuid4(),
        )
        return Response(status=204)

    @extend_schema(request=ReceiptVersion, responses=EXPORT)
    @transaction.atomic
    def export_group_wrapped(self, request, group_id, year):
        preview, _ = _preview(request.user.pk, group_id, year)
        _check(request, preview["version"])
        if preview["approvals"] != preview["required"]:
            raise service.Conflict("approval_required", "Everyone must approve this version first.")
        return _export(preview)


def routes(view):
    base = "groups/<uuid:group_id>/wrapped/<int:year>/"
    return [
        path("wrapped/<int:year>/", view.as_view({"get": "wrapped"})),
        path(
            "wrapped/<int:year>/export/",
            view.as_view({"post": "export_wrapped"}, content_negotiation_class=ExportNegotiation),
        ),
        path(base, view.as_view({"get": "group_wrapped"})),
        path(
            base + "attribution/",
            view.as_view({"put": "attribute_receipt", "delete": "withdraw_attribution"}),
        ),
        path(
            base + "approval/",
            view.as_view({"post": "approve_receipt", "delete": "withdraw_receipt"}),
        ),
        path(
            base + "export/",
            view.as_view(
                {"post": "export_group_wrapped"}, content_negotiation_class=ExportNegotiation
            ),
        ),
    ]
