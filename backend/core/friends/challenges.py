"""Recompute challenge results from selected vehicles at every read."""

import calendar
from datetime import timedelta

from django.db import transaction
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.urls import path
from django.utils import timezone
from drf_spectacular.utils import extend_schema
from rest_framework import serializers
from rest_framework.exceptions import NotFound
from rest_framework.response import Response

from . import service, stats
from .awards import ZONE, today
from .group_models import Challenge, Contestant
from .models import FriendSharing
from .serializers import Identity
from .sharing import parse


class StartChallenge(serializers.Serializer):
    group_id = serializers.UUIDField(required=False, help_text="Group ticket-free month.")
    connection_id = serializers.UUIDField(required=False, help_text="Head-to-head streak race.")
    start = serializers.DateField()

    def validate(self, attrs):
        if ("group_id" in attrs) == ("connection_id" in attrs):
            raise serializers.ValidationError("Choose a group or a friend.")
        if "group_id" in attrs and attrs["start"].day != 1:
            raise serializers.ValidationError("Choose the first day of a month.")
        if not 1 <= (attrs["start"] - today()).days <= 90:
            raise serializers.ValidationError("Choose a start in the next 90 days.")
        return attrs


class JoinChallenge(serializers.Serializer):
    audience = serializers.RegexField(r"^[a-f0-9]{64}$")


class Participant(serializers.Serializer):
    profile = Identity()
    joined = serializers.BooleanField()
    mine = serializers.BooleanField()


class Score(serializers.Serializer):
    profile = Identity()
    ticket_free = serializers.BooleanField(required=False, allow_null=True)
    longest_days = serializers.IntegerField(required=False, allow_null=True)
    rank = serializers.IntegerField(allow_null=True)


class ChallengeInfo(serializers.Serializer):
    id = serializers.UUIDField()
    group_id = serializers.UUIDField(allow_null=True)
    owner = Identity()
    kind = serializers.ChoiceField(choices=["ticket_free_month", "streak_race"])
    start = serializers.DateField()
    end = serializers.DateField()
    rules = serializers.CharField()
    state = serializers.ChoiceField(
        choices=["invited", "scheduled", "active", "finished", "incomplete"]
    )
    participants = Participant(many=True)
    audience = serializers.CharField()


class ChallengeResults(ChallengeInfo):
    progress = Score(many=True)


def _eligible(challenge, viewer, metric, contestants):
    # An unrelated group member or new friendship cannot unlock prior races.
    grants = (
        FriendSharing.objects.filter(
            friendship__in=service.connections(viewer).filter(accepted_at__isnull=False),
            owner_id__in=[c.profile_id for c in contestants if c.joined_at],
            metrics__contains=[metric],
        )
        .exclude(owner_id=viewer)
        .select_related("friendship")
    )
    return {
        grant.owner_id
        for grant in grants
        if grant.viewer_id == viewer
        and grant.friendship.accepted_at.astimezone(ZONE).date() < challenge.start
    }


def _scores(challenge, contestants, actor, day):
    if day < challenge.start or not any(c.profile_id == actor and c.joined_at for c in contestants):
        return []
    metric = "counts" if challenge.group_id else "streaks"
    if (
        challenge.friendship_id
        and not FriendSharing.objects.filter(
            friendship_id=challenge.friendship_id, owner_id=actor, metrics__contains=[metric]
        ).exists()
    ):
        return []
    visible = _eligible(challenge, actor, metric, contestants) | {actor}
    eligible = [
        c
        for c in contestants
        if c.joined_at
        and c.profile_id in visible
        and (not c.membership_id or metric in c.membership.metrics)
    ]
    if len(eligible) < 2 or not any(c.profile_id == actor for c in eligible):
        return []
    field = "ticket_free" if challenge.group_id else "longest_days"
    rows = []
    for person in eligible:
        snapshot = stats.snapshot(person.profile_id, challenge.start, min(day, challenge.end))
        value = None
        if snapshot.data[metric]["complete"]:
            value = (
                snapshot.data["counts"]["total"] == 0
                if challenge.group_id
                else snapshot.data["streaks"]["longest_days"]
            )
        rows.append({"profile": person.profile, field: value, "rank": None})
    known = [row[field] for row in rows if row[field] is not None]
    for row in rows:
        if row[field] is not None and len(known) > 1:
            row["rank"] = 1 + sum(value > row[field] for value in known)
    return sorted(rows, key=lambda row: row["rank"] or len(rows) + 1)


def _available(actor):
    return (
        Challenge.objects.filter(contestants__profile_id=actor, owner__user__is_active=True)
        .filter(
            Q(group__isnull=False)
            | Q(friendship__in=service.connections(actor).filter(accepted_at__isnull=False))
        )
        .select_related("owner")
        .order_by("-start", "pk")
    )


def _info(challenge, actor, *, detail=True):
    from .groups import _hidden, audience

    people = list(
        challenge.contestants.filter(profile__user__is_active=True)
        .exclude(profile_id__in=_hidden(actor))
        .select_related("profile", "membership")
        .order_by("pk")
    )
    if not any(c.profile_id == actor for c in people):
        raise NotFound()
    day = today()
    joined = sum(c.joined_at is not None for c in people)
    if day < challenge.start:
        state = "scheduled" if joined == len(people) and joined >= 2 else "invited"
    elif joined < 2:
        state = "incomplete"
    else:
        state = "active" if day <= challenge.end else "finished"
    data = {
        "id": challenge.pk,
        "group_id": challenge.group_id,
        "owner": challenge.owner,
        "kind": "ticket_free_month" if challenge.group_id else "streak_race",
        "start": challenge.start,
        "end": challenge.end,
        "rules": (
            "Stay ticket-free on selected vehicles for the calendar month."
            if challenge.group_id
            else "Longest ticket-free run on selected vehicles over 30 days wins."
        )
        + " Ties share rank. Missing coverage is unranked. Late reports can change results.",
        "state": state,
        "participants": [
            {"profile": c.profile, "joined": bool(c.joined_at), "mine": c.profile_id == actor}
            for c in people
        ],
        "audience": audience(challenge.pk, [Identity(c.profile).data for c in people]),
    }
    if detail:
        data["progress"] = _scores(challenge, people, actor, day)
        return ChallengeResults(data).data
    return ChallengeInfo(data).data


class ChallengeActions:
    @extend_schema(responses=ChallengeInfo(many=True))
    def challenges(self, request):
        actor = request.user.pk
        rows = self.paginate_queryset(_available(actor))
        return self.get_paginated_response([_info(row, actor, detail=False) for row in rows])

    @extend_schema(request=StartChallenge, responses={201: ChallengeResults})
    @transaction.atomic
    def start_challenge(self, request):
        from .groups import roster

        actor = request.user.pk
        data = parse(StartChallenge, request.data)
        start = data["start"]
        if "group_id" in data:
            group, members = roster(actor, data["group_id"], lock=True)
            if actor != group.owner_id:
                raise NotFound()
            if len(members) < 2:
                raise service.Conflict("more_members", "Invite another member first.")
            end = start.replace(day=calendar.monthrange(start.year, start.month)[1])
            people = {member.profile_id: member for member in members}
            target = {"group": group}
        else:
            link = service._locked_pair(actor, data["connection_id"])
            if not link.accepted_at:
                raise NotFound()
            people = {link.sender_id: None, link.recipient_id: None}
            end = start + timedelta(days=29)
            target = {"friendship": link}
        if Challenge.objects.filter(start=start, **target).exists():
            raise service.Conflict("already_scheduled", "A challenge already exists for this date.")
        challenge = Challenge.objects.create(owner_id=actor, start=start, end=end, **target)
        Contestant.objects.bulk_create(
            [
                Contestant(challenge=challenge, profile_id=profile, membership=member)
                for profile, member in people.items()
            ]
        )
        return Response(_info(challenge, actor), status=201)

    @extend_schema(responses=ChallengeResults)
    def challenge_detail(self, request, pk):
        actor = request.user.pk
        return Response(_info(get_object_or_404(_available(actor), pk=pk), actor))

    @extend_schema(request=JoinChallenge, responses=ChallengeResults)
    @transaction.atomic
    def join_challenge(self, request, pk):
        from .groups import confirm

        actor = request.user.pk
        data = parse(JoinChallenge, request.data)
        challenge = get_object_or_404(_available(actor).select_for_update(of=("self",)), pk=pk)
        if challenge.start <= today():
            raise service.Conflict("started", "Only upcoming challenges accept participants.")
        confirm(_info(challenge, actor, detail=False)["audience"], data["audience"])
        person = get_object_or_404(challenge.contestants, profile_id=actor)
        if challenge.group_id:
            if "counts" not in person.membership.metrics:
                raise service.Conflict(
                    "metric_required", "Choose group ticket counts before joining."
                )
        elif not FriendSharing.objects.filter(
            owner_id=actor, friendship_id=challenge.friendship_id, metrics__contains=["streaks"]
        ).exists():
            raise service.Conflict(
                "metric_required", "Share streaks with your rival before joining."
            )
        if not person.joined_at:
            person.joined_at = timezone.now()
            person.save(update_fields=["joined_at"])
        return Response(_info(challenge, actor))

    @extend_schema(request=None, responses={204: None})
    @transaction.atomic
    def leave_challenge(self, request, pk):
        actor = request.user.pk
        challenge = get_object_or_404(_available(actor).select_for_update(of=("self",)), pk=pk)
        if challenge.owner_id == actor or not challenge.group_id:
            challenge.delete()
        else:
            challenge.contestants.filter(profile_id=actor).delete()
        return Response(status=204)


def routes(view):
    return [
        path("challenges/", view.as_view({"get": "challenges", "post": "start_challenge"})),
        path(
            "challenges/<uuid:pk>/",
            view.as_view({"get": "challenge_detail", "delete": "leave_challenge"}),
        ),
        path("challenges/<uuid:pk>/join/", view.as_view({"post": "join_challenge"})),
    ]
