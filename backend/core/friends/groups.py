"""Groups have a separate audience and never grant access to individual stats."""

import json
import unicodedata
from secrets import compare_digest

from django.db import transaction
from django.db.models import F, Q
from django.shortcuts import get_object_or_404
from django.urls import path
from django.utils import timezone
from django.utils.crypto import salted_hmac
from drf_spectacular.utils import extend_schema
from rest_framework import serializers
from rest_framework.exceptions import NotFound
from rest_framework.response import Response

from . import buddy, service
from .challenges import ChallengeActions
from .group_models import FriendGroup, GroupMember
from .models import FriendBlock
from .serializers import Identity
from .sharing import parse

GROUP_LIMIT = 20


class GroupMetrics(serializers.Serializer):
    metrics = serializers.ListField(
        child=serializers.ChoiceField(
            choices=["counts", "fines", "payments", "streaks", "categories", "badges"]
        ),
        max_length=6,
        default=list,
    )
    history = serializers.BooleanField(default=False)

    def validate_metrics(self, values):
        return sorted(set(values))


class CreateGroup(GroupMetrics):
    name = serializers.CharField(max_length=50)

    def validate_name(self, value):
        if any(unicodedata.category(char) in {"Cc", "Cf", "Cs", "Zl", "Zp"} for char in value):
            raise serializers.ValidationError("Use a single line without hidden characters.")
        return value


class InviteMember(serializers.Serializer):
    connection_id = serializers.UUIDField()


class GroupJoin(GroupMetrics):
    audience = serializers.RegexField(r"^[a-f0-9]{64}$")


class MemberCard(serializers.Serializer):
    id = serializers.UUIDField()
    profile = Identity()
    owner = serializers.BooleanField()


class GroupCard(serializers.Serializer):
    id = serializers.UUIDField()
    name = serializers.CharField()
    state = serializers.ChoiceField(choices=["invited", "joined", "owner"])
    expires_at = serializers.DateTimeField(allow_null=True)
    members = MemberCard(many=True)
    invitations = MemberCard(many=True)
    choices = GroupMetrics()
    audience = serializers.CharField()


def _memberships():
    return (
        GroupMember.objects.filter(
            profile__user__is_active=True, group__owner__user__is_active=True
        )
        .filter(
            Q(joined_at__isnull=False) | Q(created_at__gt=timezone.now() - service.REQUEST_LIFETIME)
        )
        .filter(
            Q(profile_id=F("group__owner_id"), friendship=None)
            | Q(
                Q(
                    friendship__sender_id=F("profile_id"),
                    friendship__recipient_id=F("group__owner_id"),
                )
                | Q(
                    friendship__recipient_id=F("profile_id"),
                    friendship__sender_id=F("group__owner_id"),
                ),
                friendship__accepted_at__isnull=False,
            )
        )
        .select_related("profile", "group")
        .order_by("created_at", "pk")
    )


def _mine(actor, group_id, *, lock=False):
    if lock:
        get_object_or_404(
            FriendGroup.objects.select_for_update(of=("self",)),
            pk=group_id,
            members__profile_id=actor,
        )
    return get_object_or_404(_memberships(), group_id=group_id, profile_id=actor)


def _hidden(actor):
    outgoing = FriendBlock.objects.filter(owner_id=actor).values_list("target_id", flat=True)
    incoming = FriendBlock.objects.filter(target_id=actor).values_list("owner_id", flat=True)
    return set(outgoing.union(incoming))


def _blocked_pair(ids):
    return FriendBlock.objects.filter(owner_id__in=ids, target_id__in=ids).exists()


def roster(actor_id, group_id, *, lock=False):
    """Require the whole joined audience for actions such as image approvals."""
    mine = _mine(actor_id, group_id, lock=lock)
    if not mine.joined_at:
        raise NotFound()
    members = list(_memberships().filter(group=mine.group, joined_at__isnull=False))
    ids = {member.profile_id for member in members}
    if (
        mine.group.owner_id not in ids
        or actor_id not in ids
        or _blocked_pair(ids)
        or len(members) != mine.group.members.filter(joined_at__isnull=False).count()
    ):
        raise NotFound()
    return mine.group, members


def audience(subject, people):
    # A confirmation cannot silently apply to replacements with the same handles.
    return salted_hmac(
        "friends-audience", json.dumps([str(subject), people], sort_keys=True), algorithm="sha256"
    ).hexdigest()


def confirm(expected, supplied):
    if not compare_digest(expected, supplied):
        raise service.Conflict("audience_changed", "Review the current participants and try again.")


def _card(mine, hidden=None):
    group = mine.group
    if hidden is None:
        hidden = _hidden(mine.profile_id)
    owner = mine.profile_id == group.owner_id
    members, invites = [], []
    for member in _memberships().filter(group=group):
        if member.profile_id in hidden:
            continue
        card = {
            "id": str(member.pk),
            "profile": Identity(member.profile).data,
            "owner": member.profile_id == group.owner_id,
        }
        if member.joined_at:
            members.append(card)
        elif owner:
            invites.append(card)
    return GroupCard(
        {
            "id": group.pk,
            "name": group.name,
            "state": "owner" if owner else "joined" if mine.joined_at else "invited",
            "members": members,
            "invitations": invites,
            "expires_at": None if mine.joined_at else mine.created_at + service.REQUEST_LIFETIME,
            "choices": mine,
            "audience": audience(mine.pk, members),
        }
    ).data


class GroupActions(ChallengeActions, buddy.BuddyActions):
    @extend_schema(responses=GroupCard(many=True))
    def groups(self, request):
        actor = request.user.pk
        page = self.paginate_queryset(_memberships().filter(profile_id=actor))
        hidden = _hidden(actor)
        return self.get_paginated_response([_card(row, hidden) for row in page])

    @extend_schema(request=CreateGroup, responses={201: GroupCard})
    @transaction.atomic
    def create_group(self, request):

        data = parse(CreateGroup, request.data)
        actor = request.user.pk
        service._lock_accounts(actor)
        owner = service._my_profile(actor)
        group = FriendGroup.objects.create(owner=owner, name=data.pop("name"))
        mine = GroupMember.objects.create(
            group=group, profile=owner, joined_at=timezone.now(), **data
        )
        return Response(_card(mine), status=201)

    @extend_schema(responses=GroupCard)
    def group_detail(self, request, pk):
        return Response(_card(_mine(request.user.pk, pk)))

    @extend_schema(request=InviteMember, responses={201: GroupCard})
    @transaction.atomic
    def invite_member(self, request, pk):

        actor = request.user.pk
        data = parse(InviteMember, request.data)
        link = service._locked_pair(actor, data["connection_id"])
        mine = _mine(actor, pk, lock=True)
        if not link.accepted_at or actor != mine.group.owner_id:
            raise NotFound()
        target = link.recipient_id if actor == link.sender_id else link.sender_id
        members = GroupMember.objects.filter(group_id=pk)
        members.filter(
            joined_at=None, created_at__lte=timezone.now() - service.REQUEST_LIFETIME
        ).delete()
        if _hidden(target).intersection(members.values_list("profile_id", flat=True)):
            raise NotFound()
        if members.filter(profile_id=target).exists():
            raise service.Conflict("already_invited", "Already invited or participating.")
        if members.count() >= GROUP_LIMIT:
            raise service.Conflict("group_full", "This group has reached its member limit.")
        GroupMember.objects.create(group_id=pk, profile_id=target, friendship=link)
        return Response(_card(mine), status=201)

    @extend_schema(request=GroupJoin, responses=GroupCard)
    @transaction.atomic
    def join_group(self, request, pk):

        data = parse(GroupJoin, request.data)
        mine = _mine(request.user.pk, pk, lock=True)
        if mine.joined_at:
            raise service.Conflict("already_joined", "Already participating.")
        if _hidden(mine.profile_id).intersection(
            mine.group.members.values_list("profile_id", flat=True)
        ):
            raise NotFound()
        confirm(_card(mine)["audience"], data["audience"])
        mine.metrics, mine.history = data["metrics"], data["history"]
        mine.joined_at = timezone.now()
        mine.save()
        return Response(_card(mine))

    @extend_schema(request=GroupMetrics, responses=GroupCard)
    @transaction.atomic
    def group_metrics(self, request, pk):

        data = parse(GroupMetrics, request.data)
        mine = _mine(request.user.pk, pk, lock=True)
        if not mine.joined_at:
            raise NotFound()
        if GroupMetrics(mine).data != data:
            mine.metrics, mine.history = data["metrics"], data["history"]
            mine.save()
        return Response(_card(mine))

    @extend_schema(request=None, responses={204: None})
    @transaction.atomic
    def leave_group(self, request, pk):
        mine = _mine(request.user.pk, pk, lock=True)
        if mine.group.owner_id == request.user.pk:
            mine.group.delete()
        else:
            mine.delete()
        return Response(status=204)

    @extend_schema(request=None, responses={204: None})
    @transaction.atomic
    def remove_member(self, request, pk, member):
        mine = _mine(request.user.pk, pk, lock=True)
        if mine.group.owner_id != request.user.pk or member == mine.pk:
            raise NotFound()
        get_object_or_404(GroupMember, group_id=pk, pk=member).delete()
        return Response(status=204)


def routes(view):
    from . import challenges

    return [
        path("groups/", view.as_view({"get": "groups", "post": "create_group"})),
        path("groups/<uuid:pk>/", view.as_view({"get": "group_detail", "delete": "leave_group"})),
        path("groups/<uuid:pk>/invitations/", view.as_view({"post": "invite_member"})),
        path("groups/<uuid:pk>/join/", view.as_view({"post": "join_group"})),
        path("groups/<uuid:pk>/metrics/", view.as_view({"put": "group_metrics"})),
        path("groups/<uuid:pk>/members/<uuid:member>/", view.as_view({"delete": "remove_member"})),
        *challenges.routes(view),
        *buddy.routes(view),
    ]
