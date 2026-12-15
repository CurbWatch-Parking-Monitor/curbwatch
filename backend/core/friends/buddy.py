"""A one-stay invitation. Only an accepted recipient can read the deadline."""

from datetime import timedelta

from django.db import transaction
from django.db.models import F, Q
from django.shortcuts import get_object_or_404
from django.urls import path
from django.utils import timezone
from drf_spectacular.utils import extend_schema
from rest_framework import serializers
from rest_framework.exceptions import NotFound
from rest_framework.response import Response

from ..models import Stay
from . import service
from .group_models import BuddyTimer, GroupMember
from .serializers import Identity
from .sharing import parse


class TimerInvite(serializers.Serializer):
    connection_id = serializers.UUIDField()
    stay_id = serializers.UUIDField(help_text="The owner's current stay client_id.")
    ends_at = serializers.DateTimeField(help_text="Must match the saved timer exactly.")


class BuddyReminder(serializers.Serializer):
    minutes = serializers.ChoiceField(
        choices=[5, 10, 15, 30, 60], allow_null=True, help_text="Use null to mute."
    )


class TimerStatus(serializers.Serializer):
    id = serializers.UUIDField()
    role = serializers.ChoiceField(choices=["driver", "buddy"])
    peer = Identity()
    accepted = serializers.BooleanField()
    ends_at = serializers.DateTimeField(allow_null=True)
    remind_at = serializers.DateTimeField(allow_null=True)


def _live(now):
    return Q(
        ends_at__gt=now,
        stay__current=True,
        stay__left_at=None,
        ends_at__exact=F("stay__start") + F("stay__hours") * timedelta(hours=1),
    )


def clear_inactive(owner):
    """Called inside the driver's locked parking write, including replacements."""
    BuddyTimer.objects.filter(stay__user_id=owner).exclude(_live(timezone.now())).delete()


def expire(now):
    BuddyTimer.objects.exclude(_live(now)).delete()
    GroupMember.objects.filter(
        joined_at=None, created_at__lte=now - service.REQUEST_LIFETIME
    ).delete()


def _timers(actor):
    friends = service.connections(actor).filter(accepted_at__isnull=False)
    return (
        BuddyTimer.objects.filter(_live(timezone.now()), friendship__in=friends)
        .filter(
            Q(stay__user_id=F("friendship__sender_id"))
            | Q(stay__user_id=F("friendship__recipient_id"))
        )
        .select_related("friendship__sender", "friendship__recipient", "stay")
        .only(
            "id",
            "ends_at",
            "minutes",
            "accepted_at",
            "stay__user_id",
            "friendship__sender__display_name",
            "friendship__sender__handle",
            "friendship__recipient__display_name",
            "friendship__recipient__handle",
        )
        .order_by("ends_at", "pk")
    )


def _status(timer, actor):
    link = timer.friendship
    driver = timer.stay.user_id == actor
    reminder = None
    if not driver and timer.accepted_at and timer.minutes:
        reminder = timer.ends_at - timedelta(minutes=timer.minutes)
    return TimerStatus(
        {
            "id": timer.id,
            "role": "driver" if driver else "buddy",
            "peer": link.recipient if link.sender_id == actor else link.sender,
            "accepted": bool(timer.accepted_at),
            "ends_at": timer.ends_at if driver or timer.accepted_at else None,
            "remind_at": reminder,
        }
    ).data


class BuddyActions:
    @extend_schema(responses=TimerStatus(many=True))
    def buddy_timers(self, request):
        actor = request.user.pk
        page = self.paginate_queryset(_timers(actor))
        return self.get_paginated_response([_status(timer, actor) for timer in page])

    @extend_schema(request=TimerInvite, responses={201: TimerStatus})
    @transaction.atomic
    def invite_buddy(self, request):

        actor = request.user.pk
        data = parse(TimerInvite, request.data)
        link = service._locked_pair(actor, data["connection_id"])
        if not link.accepted_at:
            raise NotFound()
        stay = get_object_or_404(
            Stay.objects.select_for_update(),
            user_id=actor,
            client_id=data["stay_id"],
            current=True,
            left_at=None,
        )
        now = timezone.now()
        deadline = stay.start + timedelta(hours=stay.hours)
        if not stay.start <= now < deadline or data["ends_at"] != deadline:
            raise service.Conflict("timer_changed", "Check your current parking timer.")
        clear_inactive(actor)
        if BuddyTimer.objects.filter(stay=stay).exists():
            raise service.Conflict("timer_shared", "Stop the existing share first.")
        timer = BuddyTimer.objects.create(stay=stay, friendship=link, ends_at=deadline)
        return Response(_status(timer, actor), status=201)

    @extend_schema(request=BuddyReminder, responses=TimerStatus)
    def accept_buddy(self, request, pk):
        return self._buddy_choice(request, pk, accept=True)

    @extend_schema(request=BuddyReminder, responses=TimerStatus)
    def buddy_reminder(self, request, pk):
        return self._buddy_choice(request, pk, accept=False)

    @transaction.atomic
    def _buddy_choice(self, request, pk, *, accept):

        actor = request.user.pk
        minutes = parse(BuddyReminder, request.data)["minutes"]
        timer = get_object_or_404(_timers(actor).select_for_update(of=("self",)), pk=pk)
        if timer.stay.user_id == actor or (not timer.accepted_at and not accept):
            raise NotFound()
        if accept and timer.accepted_at:
            return Response(_status(timer, actor))
        if timer.ends_at <= timezone.now():
            raise NotFound()
        timer.accepted_at = timer.accepted_at or timezone.now()
        timer.minutes = minutes
        timer.save(update_fields=["accepted_at", "minutes"])
        return Response(_status(timer, actor))

    @extend_schema(request=None, responses={204: None})
    def stop_buddy(self, request, pk):
        get_object_or_404(_timers(request.user.pk), pk=pk).delete()
        return Response(status=204)


def routes(view):
    return [
        path("buddy/", view.as_view({"get": "buddy_timers", "post": "invite_buddy"})),
        path("buddy/<uuid:pk>/", view.as_view({"delete": "stop_buddy"})),
        path("buddy/<uuid:pk>/accept/", view.as_view({"post": "accept_buddy"})),
        path("buddy/<uuid:pk>/reminder/", view.as_view({"put": "buddy_reminder"})),
    ]
