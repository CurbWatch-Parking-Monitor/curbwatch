from django.conf import settings
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.urls import path
from django.utils import timezone
from django.utils.crypto import salted_hmac
from drf_spectacular.utils import OpenApiParameter, extend_schema
from rest_framework.exceptions import PermissionDenied, ValidationError
from rest_framework.response import Response
from rest_framework.throttling import SimpleRateThrottle
from rest_framework.viewsets import GenericViewSet

from .. import web
from . import feed, groups, service, sharing, social_push, wrapped
from . import serializers as wire
from .models import FriendBlock, FriendLink, FriendProfile


class SocialThrottle(SimpleRateThrottle):
    """Share per-operation budgets across both transports, including failed attempts."""

    def __init__(self, action, rate, by_ip=False):
        self.scope = action
        self.rate = f"{rate}/hour"
        self.by_ip = by_ip
        super().__init__()

    def get_cache_key(self, request, view):
        if self.by_ip:
            source = salted_hmac("friend-source", self.get_ident(request) or "").hexdigest()
            return f"friends:{self.scope}:ip:{source}"
        return f"friends:{self.scope}:user:{request.user.pk}"


class Friends(
    social_push.PushActions,
    feed.FeedActions,
    sharing.SharingActions,
    groups.GroupActions,
    wrapped.ReceiptActions,
    GenericViewSet,
):
    throttle_scope = "private"
    serializer_class = wire.FriendConnection

    def get_throttles(self):
        throttles = super().get_throttles()
        limit = {
            "save_profile": 10,
            "create_link": 20,
            "preview": 60,
            "send": 40,
            "create_group": 10,
            "invite_member": 30,
            "start_challenge": 15,
            "invite_buddy": 10,
            "report_event": 5,
        }.get(self.action)
        if limit:
            throttles.extend(
                [
                    SocialThrottle(self.action, limit),
                    SocialThrottle(self.action, limit * 5, by_ip=True),
                ]
            )
        return throttles

    def page(self, rows, serializer):
        page = self.paginate_queryset(rows)
        return self.get_paginated_response(
            serializer(page, many=True, context=self.get_serializer_context()).data
        )

    @extend_schema(responses=wire.OwnProfile)
    def profile(self, request):
        profile = FriendProfile.objects.filter(pk=request.user.pk).first()
        return Response(wire.OwnProfile({"profile": profile}).data)

    @extend_schema(request=wire.SocialProfile, responses=wire.OwnProfile)
    def save_profile(self, request):
        profile = service.save_profile(
            request.user.pk, **sharing.parse(wire.SocialProfile, request.data)
        )
        return Response(wire.OwnProfile({"profile": profile}).data)

    @extend_schema(responses=wire.OwnLink)
    def link(self, request):
        link = FriendLink.objects.filter(
            owner_id=request.user.pk, expires_at__gt=timezone.now()
        ).first()
        return Response(wire.OwnLink({"link": link}).data)

    @extend_schema(request=wire.NewLink, responses={201: wire.CreatedLink})
    def create_link(self, request):
        link, token = service.create_link(
            request.user.pk, **sharing.parse(wire.NewLink, request.data)
        )
        return Response(
            {
                **wire.LinkInfo(link).data,
                "token": token,
                "url": f"{settings.WEB_ORIGIN}/#settings/friends/{token}",
            },
            status=201,
        )

    @extend_schema(responses={204: None})
    def revoke_link(self, request, pk):
        service.revoke_link(request.user.pk, pk)
        return Response(status=204)

    @extend_schema(request=wire.PreviewInput, responses=wire.LinkPreview)
    def preview(self, request):
        link = service.preview(request.user.pk, **sharing.parse(wire.PreviewInput, request.data))
        return Response(wire.LinkPreview(link).data)

    @extend_schema(
        parameters=[OpenApiParameter("direction", str, enum=["received", "sent"])],
        responses=wire.FriendConnection(many=True),
    )
    def requests(self, request):
        rows = service.connections(request.user.pk).filter(accepted_at=None)
        direction = request.query_params.get("direction")
        if direction == "received":
            rows = rows.filter(recipient_id=request.user.pk)
        elif direction == "sent":
            rows = rows.filter(sender_id=request.user.pk)
        elif direction is not None:
            raise ValidationError({"direction": "Choose received or sent."})
        return self.page(rows.order_by("-created_at", "pk"), wire.FriendConnection)

    @extend_schema(
        request=wire.FriendTarget,
        responses={200: wire.FriendConnection, 201: wire.FriendConnection},
    )
    @transaction.atomic
    def send(self, request):
        values = sharing.parse(wire.FriendTarget, request.data)
        choices = values.pop("sharing", None)
        row, created = service.send(request.user.pk, **values)
        if choices is not None and created:
            sharing.change(row, request.user.pk, choices)
        return Response(self.get_serializer(row).data, status=201 if created else 200)

    @extend_schema(request=sharing.AcceptRequest, responses=wire.FriendConnection)
    def accept(self, request, pk):
        choices = sharing.parse(sharing.AcceptRequest, request.data).get("sharing")
        return Response(self.get_serializer(service.accept(request.user.pk, pk, choices)).data)

    @extend_schema(request=None, responses={204: None})
    def decline(self, request, pk):
        service.dismiss(request.user.pk, pk, decline=True)
        return Response(status=204)

    @extend_schema(request=None, responses={204: None})
    def cancel(self, request, pk):
        service.dismiss(request.user.pk, pk, decline=False)
        return Response(status=204)

    @extend_schema(responses=wire.FriendConnection(many=True))
    def list(self, request):
        rows = service.connections(request.user.pk).filter(accepted_at__isnull=False)
        return self.page(rows.order_by("-accepted_at", "pk"), wire.FriendConnection)

    @extend_schema(responses=wire.FriendConnection)
    def retrieve(self, request, pk):
        row = get_object_or_404(
            service.connections(request.user.pk), pk=pk, accepted_at__isnull=False
        )
        return Response(self.get_serializer(row).data)

    @extend_schema(responses={204: None})
    def destroy(self, request, pk):
        service.remove(request.user.pk, pk)
        return Response(status=204)

    @extend_schema(responses=wire.BlockedFriend(many=True))
    def blocks(self, request):
        rows = FriendBlock.objects.filter(owner_id=request.user.pk).select_related("target")
        return self.page(rows.order_by("-created_at", "pk"), wire.BlockedFriend)

    @extend_schema(request=wire.NewBlock, responses={201: wire.BlockedFriend})
    def block(self, request):
        record = service.block(request.user.pk, **sharing.parse(wire.NewBlock, request.data))
        return Response(wire.BlockedFriend(record).data, status=201)

    @extend_schema(responses={204: None})
    def unblock(self, request, pk):
        service.unblock(request.user.pk, pk)
        return Response(status=204)


class BrowserFriends(web.Private, Friends):
    def initial(self, request, *args, **kwargs):
        super().initial(request, *args, **kwargs)
        if not request.headers.get("X-CurbWatch-Owner"):
            raise PermissionDenied("The signed-in account is required.")


def routes(view):
    return [
        *social_push.routes(view),
        *feed.routes(view),
        *sharing.routes(view),
        *groups.routes(view),
        *wrapped.routes(view),
        path("", view.as_view({"get": "list"})),
        path("profile/", view.as_view({"get": "profile", "put": "save_profile"})),
        path("links/", view.as_view({"get": "link", "post": "create_link"})),
        path("links/preview/", view.as_view({"post": "preview"})),
        path("links/<uuid:pk>/", view.as_view({"delete": "revoke_link"})),
        path("requests/", view.as_view({"get": "requests", "post": "send"})),
        path("requests/<uuid:pk>/accept/", view.as_view({"post": "accept"})),
        path("requests/<uuid:pk>/decline/", view.as_view({"post": "decline"})),
        path("requests/<uuid:pk>/cancel/", view.as_view({"post": "cancel"})),
        path("blocks/", view.as_view({"get": "blocks", "post": "block"})),
        path("blocks/<uuid:pk>/", view.as_view({"delete": "unblock"})),
        path("<uuid:pk>/", view.as_view({"get": "retrieve", "delete": "destroy"})),
    ]
