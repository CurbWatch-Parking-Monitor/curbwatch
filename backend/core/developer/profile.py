"""All mutations require browser authentication, CSRF and account ownership."""

import secrets
from urllib.parse import urlsplit

from django.conf import settings
from django.contrib.auth.hashers import check_password
from django.db import transaction
from django.utils import timezone
from rest_framework import serializers
from rest_framework.exceptions import AuthenticationFailed, ValidationError
from rest_framework.response import Response
from rest_framework.views import APIView

from core.auth import digest
from core.models import Session, User, Vehicle
from core.web import Private

from . import hooks
from .access import SCOPES, month, plan_for, usage_info
from .models import AgentGrant, DeveloperKey, HookDelivery, Usage, Webhook


def revoke(user):
    now = timezone.now()
    keys = DeveloperKey.objects.filter(user=user, revoked=None)
    AgentGrant.objects.filter(key__in=keys, revoked=None).update(revoked=now)
    Webhook.objects.filter(key__in=keys).update(paused=True)
    keys.update(revoked=now)


def ids(obj):
    return list(obj.vehicles.values_list("id", flat=True))


def describe_hook(hook):
    return dict(
        id=hook.pk,
        destination=hook.destination,
        events=hook.events,
        vehicles=ids(hook),
        verified=hook.verified,
        paused=hook.paused,
        history=list(
            hook.hookdelivery_set.order_by("-created").values(
                "id", "created", "state", "event", "attempts", "status"
            )[:10]
        ),
    )


def details(user):
    key = DeveloperKey.objects.filter(user=user, revoked=None).first()
    current = month(timezone.now())
    usage = Usage.objects.filter(user=user, month=current).first() or Usage(
        user=user, month=current
    )
    result = dict(
        key=None,
        usage=usage_info(plan_for(user.pk), usage),
        agents=[],
        hooks=[],
        docs=settings.API_ORIGIN + "/docs/",
        mcp=settings.MCP_ORIGIN + "/mcp",
        events=hooks.EVENTS,
        scopes=SCOPES,
        vehicles=list(Vehicle.objects.filter(user=user).values("id", "city_id", "state", "plate")),
    )
    if key and key.active:
        result["key"] = dict(
            id=key.pk,
            prefix=key.prefix,
            created=key.created,
            last_used=key.last_used,
            scopes=key.scopes,
            vehicles=ids(key),
        )
        result["agents"] = [
            dict(id=a.id, label=a.label, created=a.created, scopes=a.scopes, vehicles=ids(a))
            for a in key.agentgrant_set.filter(revoked=None, refresh_expires__gt=timezone.now())
        ]
        result["hooks"] = [describe_hook(h) for h in key.webhook_set.all()]
    return result


class Change(serializers.Serializer):
    action = serializers.ChoiceField(
        choices=[
            "create",
            "replace",
            "revoke",
            "connect",
            "deny",
            "disconnect",
            "subscribe",
            "verify",
            "test",
            "pause",
            "resume",
            "rotate",
            "remove",
        ]
    )
    id = serializers.UUIDField(required=False)
    key = serializers.UUIDField(required=False)
    password = serializers.CharField(
        trim_whitespace=False, write_only=True, max_length=512, required=False
    )
    vehicles = serializers.ListField(child=serializers.UUIDField(), max_length=100, default=list)
    scopes = serializers.ListField(
        child=serializers.ChoiceField(choices=SCOPES), max_length=4, default=list
    )
    nonce = serializers.CharField(max_length=64, required=False)
    destination = serializers.URLField(max_length=2048, required=False)
    events = serializers.ListField(
        child=serializers.ChoiceField(choices=hooks.EVENTS), max_length=5, default=list
    )


def update_hook(key, data, vehicles):
    action = data["action"]
    if action == "subscribe":
        if (
            not settings.DEVELOPER_HOOKS
            or key.webhook_set.count() >= plan_for(key.user_id).webhook_destinations
        ):
            raise ValidationError("Webhook limit reached or delivery disabled.")
        events = data["events"]
        if not vehicles or not events:
            raise ValidationError("Select vehicles and events.")
        if any(
            ("tickets:read" if e.startswith("ticket.") else "checks:run") not in key.scopes
            for e in events
        ):
            raise ValidationError("The key lacks permission for these events.")
        url = hooks.validate_url(data.get("destination", ""))
        hook = Webhook.objects.create(key=key, destination=url, events=events, secret=b"")
        hook.vehicles.set(vehicles)
        secret = hooks.rotate(hook)
        HookDelivery.objects.create(hook=hook, event="webhook.verify")
        return {"signing_secret": secret}
    hook = key.webhook_set.filter(pk=data.get("id")).first()
    if not hook:
        raise ValidationError("Unknown destination.")
    if action == "remove":
        hook.delete()
    elif action == "rotate":
        return {"signing_secret": hooks.rotate(hook)}
    elif action in ("pause", "resume"):
        hook.paused = action == "pause"
        hook.save(update_fields=["paused"])
        if hook.paused:
            hook.hookdelivery_set.filter(state="pending").update(state="cancelled")
    else:
        if hook.paused or (not hook.verified and action == "test"):
            raise ValidationError("Resume and verify this destination first.")
        HookDelivery.objects.create(
            hook=hook, event="webhook.test" if action == "test" else "webhook.verify"
        )
    return {}


class Profile(Private, APIView):
    @property
    def throttle_scope(self):
        return "private" if self.request.method == "GET" else "auth"

    def initial(self, request, *args, **kwargs):
        if request.headers.get("X-API-Key"):
            raise AuthenticationFailed("Sign in through the web app.")
        super().initial(request, *args, **kwargs)

    def get(self, request):
        result = details(request.user)
        if nonce := request.query_params.get("consent"):
            from .oauth import pending

            item = pending(nonce)
            result["consent"] = {
                "label": item["label"],
                "scopes": item["scopes"],
                "host": urlsplit(item["params"]["redirect_uri"]).netloc,
            }
        return Response(result)

    @transaction.atomic
    def post(self, request):
        form = Change(data=request.data)
        form.is_valid(raise_exception=True)
        data = form.validated_data
        user = User.objects.select_for_update().get(pk=request.user.pk)
        if (
            not user.is_active
            or not Session.objects.filter(
                pk=request.auth.pk,
                browser=True,
                password_tag=user.get_session_auth_hash(),
                expires_at__gt=timezone.now(),
            ).exists()
        ):
            raise AuthenticationFailed("Sign in again.")
        action = data["action"]
        key = DeveloperKey.objects.select_for_update().filter(user=user, revoked=None).first()
        if key and not key.active:
            revoke(user)
            key = None
        if (key and (action == "create" or data.get("key") != key.pk)) or (
            not key and action != "create"
        ):
            raise ValidationError("API access changed. Refresh and try again.")
        requested = set(data["vehicles"])
        vehicles = list(
            Vehicle.objects.filter(pk__in=requested, user=user).values_list("id", flat=True)
        )
        if requested != set(vehicles):
            raise ValidationError("Choose enrolled vehicles from your account.")
        scopes = sorted(set(data["scopes"]))
        response = {}
        if action in ("create", "replace"):
            if not check_password(data.get("password", ""), user.password):
                raise ValidationError("Check your current password.")
            if not scopes or (set(scopes) - {"activity:read"} and not vehicles):
                raise ValidationError("Choose permissions and select a vehicle for private access.")
            if key:
                revoke(user)
            secret = "cw_" + secrets.token_urlsafe(32)
            key = DeveloperKey.objects.create(
                user=user,
                digest=digest(secret.encode()),
                prefix=secret[:11],
                password_tag=user.get_session_auth_hash(),
                scopes=scopes,
            )
            key.vehicles.set(vehicles)
            response["secret"] = secret
        elif action == "revoke":
            revoke(user)
        elif action == "disconnect":
            key.agentgrant_set.filter(pk=data.get("id")).update(revoked=timezone.now())
        else:
            if not requested <= set(ids(key)) or not set(scopes) <= set(key.scopes):
                raise ValidationError("Only granted vehicles and permissions can be shared.")
            if action in ("connect", "deny"):
                from .oauth import decide

                response["redirect"] = decide(
                    key, data.get("nonce", ""), action == "connect", scopes, vehicles
                )
            else:
                response = update_hook(key, data, vehicles)
        return Response({**details(user), **response})
