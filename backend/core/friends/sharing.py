"""A permission belongs to one direction of one friendship, never a whole account."""

from datetime import date

from django.db import transaction
from django.shortcuts import get_object_or_404
from django.urls import path
from django.utils import timezone
from drf_spectacular.utils import OpenApiParameter, extend_schema
from rest_framework import serializers
from rest_framework.exceptions import ValidationError
from rest_framework.response import Response

from ..models import Ticket, Vehicle
from . import awards, contracts, service, stats
from .models import FriendEvent, FriendSelection, FriendSharing

METRICS = ("counts", "fines", "payments", "categories", "streaks", "badges", "activity")
PERIOD = OpenApiParameter("period", str, enum=["month", "year", "all"])


class Choices(serializers.Serializer):
    metrics = serializers.ListField(
        child=serializers.ChoiceField(choices=METRICS), default=list, max_length=len(METRICS)
    )
    history = serializers.BooleanField(default=False)
    boards = serializers.ListField(
        child=serializers.ChoiceField(choices=list(awards.BOARDS)),
        default=list,
        max_length=len(awards.BOARDS),
    )
    extra_badges = serializers.ListField(
        child=serializers.ChoiceField(choices=awards.EXTRA),
        default=list,
        max_length=len(awards.EXTRA),
    )

    def to_internal_value(self, data):
        if isinstance(data, dict) and set(data) - self.fields.keys():
            raise ValidationError({"detail": "Unexpected sharing fields."})
        return super().to_internal_value(data)

    def validate(self, attrs):
        metrics = set(attrs["metrics"])
        if any(awards.BOARDS[b][0] not in metrics for b in attrs["boards"]):
            raise ValidationError("Each board needs permission to share its metric.")
        if attrs["extra_badges"] and "badges" not in metrics:
            raise ValidationError("Extra badges require badge permission.")
        for key in ("metrics", "boards", "extra_badges"):
            attrs[key] = sorted(set(attrs[key]))
        return attrs


class AcceptRequest(serializers.Serializer):
    sharing = Choices(required=False)


class Selection(serializers.Serializer):
    vehicles = serializers.ListField(child=serializers.UUIDField(), max_length=250)
    excluded = serializers.ListField(child=serializers.UUIDField(), max_length=5000)


class Title(serializers.Serializer):
    badge = serializers.ChoiceField(choices=awards.BADGES, allow_null=True)


def parse(form, data):
    serializer = form(data=data)
    serializer.is_valid(raise_exception=True)
    if set(data) - serializer.fields.keys():
        raise ValidationError("Unexpected fields.")
    return serializer.validated_data


def own_selection(user):
    row = FriendSelection.objects.filter(user_id=user).first()
    if row is None:
        return {"vehicles": [], "excluded": []}
    return dict(
        vehicles=list(row.vehicles.filter(user_id=user).values_list("pk", flat=True)),
        excluded=list(
            row.excluded.filter(vehicle__user_id=user).values_list("public_id", flat=True)
        ),
    )


@transaction.atomic
def select(actor, vehicles, excluded):
    service._lock_accounts(actor)
    monitored = set(
        Vehicle.objects.filter(user_id=actor, pk__in=vehicles).values_list("pk", flat=True)
    )
    tickets = dict(
        Ticket.objects.filter(vehicle_id__in=monitored, public_id__in=excluded).values_list(
            "public_id", "pk"
        )
    )
    if monitored != set(vehicles) or set(tickets) != set(excluded):
        raise ValidationError("Choose your own monitored vehicles and their tickets.")
    old = own_selection(actor)
    if set(old["vehicles"]) == monitored and set(old["excluded"]) == set(tickets):
        return old
    row, _ = FriendSelection.objects.update_or_create(user_id=actor, defaults={"equipped": ""})
    row.vehicles.set(monitored)
    row.excluded.set(tickets.values())
    # A previous selection must never masquerade as a new event.
    shares = FriendSharing.objects.filter(owner_id=actor)
    shares.update(cursor={})
    FriendEvent.objects.filter(share__in=shares).delete()
    return own_selection(actor)


def permission(row, actor):
    return FriendSharing.objects.filter(friendship=row, owner_id=actor).first() or FriendSharing(
        friendship=row, owner_id=actor
    )


def change(row, actor, values):
    """Caller holds both participant locks. A retry must not reset the activity baseline."""
    share = permission(row, actor)
    if share.pk and Choices(share).data == values:
        return share
    for key, value in values.items():
        setattr(share, key, value)
    share.cursor = {}
    share.save()
    share.events.all().delete()
    return share


def public_stats(share, start, end):
    if not share.friendship.accepted_at:
        return {}
    visible = set(share.metrics) - {"badges", "activity"}
    data = {}
    if visible:
        start = awards.lower(awards.since(share), start)
        snap = stats.snapshot(share.owner_id, start, end)
        data = {k: v for k, v in snap.data.items() if k in visible}
        empty = bool(start and start > end)
        data["window"] = dict(
            start=start,
            end=None if empty else end,
            empty=empty,
            delayed=snap.delayed,
            complete=snap.complete,
        )
    if "badges" in share.metrics:
        data.update(awards.titles(share.owner_id, share))
    return data


def period(request):
    return awards.window(request.query_params.get("period", "all"))


def active(actor, pk):
    return get_object_or_404(service.connections(actor), pk=pk, accepted_at__isnull=False)


def other(row, actor):
    return row.recipient_id if row.sender_id == actor else row.sender_id


class SharingActions:
    @extend_schema(responses=Selection)
    def selection(self, request):
        return Response(own_selection(request.user.pk))

    @extend_schema(request=Selection, responses=Selection)
    def select_sources(self, request):
        return Response(select(request.user.pk, **parse(Selection, request.data)))

    @extend_schema(responses=Choices)
    def sharing(self, request, pk):
        row = get_object_or_404(service.connections(request.user.pk), pk=pk)
        return Response(Choices(permission(row, request.user.pk)).data)

    @extend_schema(request=Choices, responses=Choices)
    @transaction.atomic
    def set_sharing(self, request, pk):
        row = service._locked_pair(request.user.pk, pk)
        return Response(Choices(change(row, request.user.pk, parse(Choices, request.data))).data)

    @extend_schema(request=Choices, parameters=[PERIOD], responses=contracts.ProfileStats)
    def preview_sharing(self, request, pk):
        actor = request.user.pk
        row = get_object_or_404(service.connections(actor), pk=pk)
        # Only the owner can preview their own hypothetical grant.
        row.accepted_at = row.accepted_at or timezone.now()
        share = FriendSharing(friendship=row, owner_id=actor, **parse(Choices, request.data))
        return Response(public_stats(share, *period(request)))

    @extend_schema(
        operation_id="friends_peer_stats", parameters=[PERIOD], responses=contracts.ProfileStats
    )
    def peer_stats(self, request, pk):
        actor = request.user.pk
        row = active(actor, pk)
        return Response(public_stats(permission(row, other(row, actor)), *period(request)))

    @extend_schema(parameters=[PERIOD], responses=contracts.Comparison)
    def compare(self, request, pk):
        actor = request.user.pk
        row = active(actor, pk)
        share = permission(row, other(row, actor))
        start, end = period(request)
        start = awards.lower(start, awards.since(share))
        peer = public_stats(share, start, end)
        mine = stats.snapshot(actor, start, end).data
        return Response({"peer": peer, "me": {k: v for k, v in mine.items() if k in peer}})

    @extend_schema(parameters=[PERIOD], responses=contracts.ProfileStats)
    def own_stats(self, request):
        snap = stats.snapshot(request.user.pk, *period(request))
        return Response(
            dict(
                **snap.data,
                window=dict(
                    start=snap.start, end=snap.end, complete=snap.complete, delayed=snap.delayed
                ),
            )
        )

    @extend_schema(
        parameters=[PERIOD, OpenApiParameter("board", str, enum=list(awards.BOARDS))],
        responses=contracts.FriendsLeaderboard,
    )
    def leaderboard(self, request):
        board = request.query_params.get("board", "most_wanted")
        start, end = awards.window(request.query_params.get("period", "month"))
        contest = awards.Contest(request.user.pk)
        rows = contest.ranking(board, start, end)
        if start is None:
            start = stats.comparable_start(request.user.pk, end)
        return self.get_paginated_response_wrapper(rows, board=board, start=start, end=end)

    def get_paginated_response_wrapper(self, rows, **context):
        page = self.paginate_queryset(rows)
        response = self.get_paginated_response(page)
        response.data.update(context)
        return response

    @extend_schema(responses=contracts.EarnedBadges)
    def badges(self, request):
        return Response(awards.titles(request.user.pk))

    @extend_schema(request=Title, responses=contracts.EarnedBadges)
    @transaction.atomic
    def equip(self, request):
        actor = request.user.pk
        service._lock_accounts(actor)
        badge = parse(Title, request.data)["badge"]
        if badge and badge not in awards.earned(actor):
            raise ValidationError({"badge": "Choose an earned badge."})
        row, _ = FriendSelection.objects.get_or_create(user_id=actor)
        row.equipped = badge or ""
        row.save(update_fields=["equipped"])
        return Response(awards.titles(actor))

    @extend_schema(
        parameters=[
            OpenApiParameter("month", str, description="YYYY-MM. Defaults to the previous month.")
        ],
        responses=contracts.MonthlyAwards,
    )
    def prizes(self, request):
        today = awards.today()
        default = (today.replace(day=1) - awards.DAY).strftime("%Y-%m")
        try:
            month = date.fromisoformat(request.query_params.get("month", default) + "-01")
            if not 2000 <= month.year <= today.year or month > today:
                raise ValueError
        except ValueError as exc:
            raise ValidationError("Choose a past or current month (YYYY-MM).") from exc
        end = (month.replace(day=28) + 4 * awards.DAY).replace(day=1) - awards.DAY
        contest = awards.Contest(request.user.pk)
        return Response(
            dict(
                month=month.strftime("%Y-%m"),
                finalized=today > end + awards.GRACE,
                awards=awards.monthly(contest, month.year, month.month),
            )
        )


def routes(view):
    return [
        path("selection/", view.as_view({"get": "selection", "put": "select_sources"})),
        path("stats/", view.as_view({"get": "own_stats"})),
        path("<uuid:pk>/sharing/", view.as_view({"get": "sharing", "put": "set_sharing"})),
        path("<uuid:pk>/sharing/preview/", view.as_view({"post": "preview_sharing"})),
        path("<uuid:pk>/stats/", view.as_view({"get": "peer_stats"})),
        path("<uuid:pk>/compare/", view.as_view({"get": "compare"})),
        path("leaderboard/", view.as_view({"get": "leaderboard"})),
        path("badges/", view.as_view({"get": "badges", "put": "equip"})),
        path("awards/", view.as_view({"get": "prizes"})),
    ]
