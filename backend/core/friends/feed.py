"""Private deliveries tied to a live, directional grant. No global activity stream."""

import logging
from datetime import date, timedelta

from django.db import transaction
from django.db.models import Subquery
from django.shortcuts import get_object_or_404
from django.urls import path
from django.utils import timezone
from django.utils.crypto import salted_hmac
from drf_spectacular.utils import OpenApiParameter, extend_schema
from rest_framework import serializers
from rest_framework.exceptions import NotFound
from rest_framework.response import Response

from ..models import AbuseReport
from . import awards, service, stats
from .models import FriendEvent, FriendMute, FriendSelection, FriendSharing
from .serializers import Identity
from .sharing import active, parse

log = logging.getLogger(__name__)
REACTIONS = ["😂", "💀", "🫡", "😭", "🎉", "🎫"]
STREAKS = (7, 30, 60, 90, 180, 365)


class Reaction(serializers.Serializer):
    reaction = serializers.ChoiceField(choices=REACTIONS)


class FeedPost(serializers.Serializer):
    id = serializers.UUIDField()
    friendship_id = serializers.UUIDField()
    peer = Identity()
    event = serializers.CharField()
    value = serializers.CharField(allow_blank=True)
    day = serializers.DateField()
    reaction = serializers.CharField(allow_null=True)


class ReportReference(serializers.Serializer):
    reference = serializers.UUIDField()


class Mute(serializers.Serializer):
    muted = serializers.BooleanField()


class Report(serializers.Serializer):
    message = serializers.CharField(max_length=3200)


def _eligible():
    return FriendSharing.objects.filter(
        metrics__contains=["activity"],
        friendship__accepted_at__isnull=False,
        friendship__sender__user__is_active=True,
        friendship__recipient__user__is_active=True,
    ).select_related("friendship", "owner")


def _opt_in(share):
    return max(share.updated_at, share.friendship.accepted_at)


def _key(ticket):
    return (ticket.vehicle.city_id, ticket.number.strip().upper())


def new_ticket(vehicle, ticket):
    """Runs only for newly created citations on a non-initial successful lookup."""
    day = stats.day_of(ticket)
    if (
        not day
        or day > awards.today()
        or day < timezone.localdate(vehicle.last_success, awards.ZONE)
    ):
        return
    shares = _eligible().filter(owner_id=vehicle.user_id)
    if not shares.exists():
        return
    selection = FriendSelection.objects.filter(user_id=vehicle.user_id, vehicles=vehicle).first()
    if (
        not selection
        or selection.excluded.filter(
            vehicle__city_id=vehicle.city_id, number__iexact=ticket.number
        ).exists()
    ):
        return
    # A second registration with the same citation does not create a new event.
    if (
        selection.vehicles.filter(city_id=vehicle.city_id, ticket__number__iexact=ticket.number)
        .exclude(pk=vehicle.pk)
        .exists()
    ):
        return
    event_key = salted_hmac("friends-ticket", str(_key(ticket))).hexdigest()
    for share in shares.select_for_update(of=("self",)):
        # No retrospective posts, even when earlier history is visible.
        if day <= timezone.localdate(max(_opt_in(share), selection.updated_at), awards.ZONE):
            continue
        if "counts" in share.metrics:
            share.events.get_or_create(key=event_key, defaults=dict(kind="ticket", ticket=ticket))
        if "badges" in share.metrics and ("counts" in share.metrics or "fines" in share.metrics):
            # Only this signal, never a backfill, may trigger ticket-based milestones.
            share.cursor["fresh"] = True
            share.save(update_fields=["cursor"])


def _contest(viewer, cache):
    if viewer not in cache:
        cache[viewer] = awards.Contest(viewer)
    return cache[viewer]


def _signals(share, cache):
    """A rank is always relative to this viewer. Do not include anyone else's name."""
    today = awards.today()
    signals = {}
    if "streaks" in share.metrics:
        streak = stats.snapshot(share.owner_id, awards.since(share), today).data["streaks"]
        days = streak["current_days"]
        if days is not None:
            for threshold in STREAKS:
                if days >= threshold and today - timedelta(
                    days=days - threshold
                ) >= timezone.localdate(_opt_in(share), awards.ZONE):
                    first = today - timedelta(days=days - 1)
                    signals[f"streak:{first}:{threshold}"] = ["streak", str(threshold)]
    if "badges" in share.metrics:
        for badge in awards.earned(share.owner_id, share):
            signals[f"badge:{badge}"] = ["badge", badge]
    if share.boards:
        contest = _contest(share.viewer_id, cache)
        for board in share.boards:
            if awards.BOARDS[board][0] not in share.metrics:
                continue
            rows = contest.ranking(board, *awards.window("month", today))
            if len(rows) > 1:
                for row in rows:
                    if row["friendship_id"] == share.friendship_id:
                        signals[f"rank:{today:%Y-%m}:{board}"] = ["rank", f"{board}:{row['rank']}"]
        last = (today - awards.GRACE).replace(day=1) - awards.DAY
        if last + awards.GRACE >= timezone.localdate(_opt_in(share), awards.ZONE):
            for board in awards.monthly(contest, last.year, last.month, share.friendship_id):
                signals[f"award:{last:%Y-%m}:{board}"] = ["award", f"{last:%Y-%m}:{board}"]
    return signals


@transaction.atomic
def refresh(pk):
    share = _eligible().select_for_update(of=("self",), skip_locked=True).filter(pk=pk).first()
    if not share:
        return
    now = _signals(share, {})
    baseline = share.cursor.get("signals")
    if baseline is not None:
        for key, (kind, value) in now.items():
            if baseline.get(key) == [kind, value] or (kind == "rank" and key not in baseline):
                continue
            if (
                kind == "badge"
                and value not in {"urban_legend", "reformed_citizen", "local_celebrity"}
                and not share.cursor.get("fresh")
            ):
                continue
            # One rank change per board and period. Never transfer reactions between ranks.
            if kind == "rank":
                share.events.filter(key=key).delete()
            share.events.get_or_create(key=key, defaults={"kind": kind, "value": value})
    share.cursor = {"signals": now}
    share.save(update_fields=["cursor"])


def publish():
    for pk in _eligible().order_by("pk").values_list("pk", flat=True).iterator():
        try:
            refresh(pk)
        except Exception as exc:
            # One malformed source must not stall unrelated accounts.
            log.error("Friends activity refresh failed (%s)", type(exc).__name__)


def audience(actor, sent):
    pairs = service.connections(actor).filter(accepted_at__isnull=False)
    grants = _eligible().filter(friendship__in=pairs)
    if sent:
        grants = grants.filter(owner_id=actor)
    else:
        grants = grants.exclude(owner_id=actor).exclude(
            friendship_id__in=FriendMute.objects.filter(viewer_id=actor).values("friendship_id")
        )
    events = FriendEvent.objects.filter(share_id__in=Subquery(grants.values("pk")))
    if sent:
        # Standings depend on the reader's other friends. Only disclose a deliberate
        # reaction to the author and never disclose the reader's rankings.
        events = events.exclude(kind__in=["rank", "award"], reaction="")
    return (
        events.select_related(
            "share__friendship__sender",
            "share__friendship__recipient",
            "share__owner",
            "ticket__vehicle",
        )
        .defer("ticket__details", "ticket__vehicle__plate")
        .order_by("-created_at", "-id")
    )


def visible(event, cache):
    share = event.share
    if event.created_at < _opt_in(share):
        return False
    if event.kind == "ticket":
        if "counts" not in share.metrics or event.ticket is None:
            return False
        key = ("tickets", share.pk)
        if key not in cache:
            start = timezone.localdate(_opt_in(share), awards.ZONE) + awards.DAY
            cache[key] = stats.snapshot(share.owner_id, start, awards.today()).citations
        return _key(event.ticket) in cache[key]
    if event.kind == "award":
        month, board = event.value.split(":")
        day = date.fromisoformat(month + "-01")
        key = ("award", share.pk, month)
        if key not in cache:
            cache[key] = awards.monthly(
                _contest(share.viewer_id, cache), day.year, day.month, share.friendship_id
            )
        return board in cache[key]
    key = ("signals", share.pk)
    if key not in cache:
        cache[key] = _signals(share, cache)
    return cache[key].get(event.key) == [event.kind, event.value]


def permitted(actor, pk):
    event = get_object_or_404(audience(actor, False).select_for_update(of=("self",)), pk=pk)
    if not visible(event, {}):
        raise NotFound()
    return event


def payload(event, sent):
    share = event.share
    peer = (
        share.friendship.recipient
        if share.friendship.sender_id == share.owner_id
        else share.friendship.sender
    )
    return dict(
        id=event.pk,
        friendship_id=share.friendship_id,
        peer=Identity(peer if sent else share.owner).data,
        event="reaction" if sent and event.kind in {"rank", "award"} else event.kind,
        value=event.value if not (sent and event.kind in {"rank", "award"}) else "",
        day=timezone.localdate(event.created_at, awards.ZONE),
        reaction=event.reaction or None,
    )


class FeedActions:
    @extend_schema(parameters=[OpenApiParameter("sent", bool)], responses=FeedPost(many=True))
    def feed(self, request):
        sent = request.query_params.get("sent") == "true"
        # Never expose pre-filter counts, offsets or reactions for withdrawn events.
        cache = {}
        events = audience(request.user.pk, sent)
        ids = [e.pk for e in events.iterator(chunk_size=100) if visible(e, cache)]
        page = self.paginate_queryset(ids)
        return self.get_paginated_response([payload(e, sent) for e in events.filter(pk__in=page)])

    @extend_schema(request=Reaction, responses={204: None})
    @transaction.atomic
    def react(self, request, pk):
        event = permitted(request.user.pk, pk)
        event.reaction = parse(Reaction, request.data)["reaction"]
        event.save(update_fields=["reaction"])
        return Response(status=204)

    @extend_schema(request=None, responses={204: None})
    @transaction.atomic
    def undo_reaction(self, request, pk):
        event = permitted(request.user.pk, pk)
        event.reaction = ""
        event.save(update_fields=["reaction"])
        return Response(status=204)

    @extend_schema(request=Report, responses={201: ReportReference})
    @transaction.atomic
    def report_event(self, request, pk):
        event = permitted(request.user.pk, pk)
        message = parse(Report, request.data)["message"]
        report = AbuseReport.objects.create(
            category=AbuseReport.Category.HARASSMENT,
            ongoing=AbuseReport.Ongoing.UNSURE,
            message=f"Friends event {pk} from @{event.share.owner.handle}\n{message}",
        )
        return Response({"reference": report.reference}, status=201)

    @extend_schema(responses=Mute)
    def mute_status(self, request, pk):
        row = active(request.user.pk, pk)
        return Response(
            {"muted": FriendMute.objects.filter(friendship=row, viewer_id=request.user.pk).exists()}
        )

    @extend_schema(request=Mute, responses=Mute)
    @transaction.atomic
    def mute(self, request, pk):
        actor = request.user.pk
        row = service._locked_pair(actor, pk)
        if not row.accepted_at:
            raise NotFound()
        data = parse(Mute, request.data)
        if data["muted"]:
            FriendMute.objects.get_or_create(friendship=row, viewer_id=actor)
        else:
            FriendMute.objects.filter(friendship=row, viewer_id=actor).delete()
        return Response(data)


def routes(view):
    return [
        path("feed/", view.as_view({"get": "feed"})),
        path("feed/<uuid:pk>/reaction/", view.as_view({"put": "react", "delete": "undo_reaction"})),
        path("feed/<uuid:pk>/report/", view.as_view({"post": "report_event"})),
        path("<uuid:pk>/mute/", view.as_view({"get": "mute_status", "put": "mute"})),
    ]
