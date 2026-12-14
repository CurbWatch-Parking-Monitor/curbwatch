"""MCP SDK handles discovery, redirect matching and PKCE. The web profile owns consent."""

import re
import secrets
from datetime import timedelta

from asgiref.sync import sync_to_async
from django.conf import settings
from django.core.cache import cache
from django.db import transaction
from django.utils import timezone
from mcp.server.auth.provider import (
    AccessToken,
    AuthorizationCode,
    AuthorizeError,
    RefreshToken,
    RegistrationError,
    TokenError,
    construct_redirect_uri,
)
from mcp.shared.auth import OAuthClientInformationFull, OAuthToken
from rest_framework.exceptions import ValidationError

from core.auth import digest

from .access import SCOPES
from .hooks import vault
from .models import AgentClient, AgentGrant


def resource():
    return settings.MCP_ORIGIN + "/mcp"


def hashed(token):
    return digest(token.encode())


def pending(nonce):
    if not re.fullmatch("[A-Za-z0-9_-]{43}", nonce):
        raise ValidationError("Invalid agent request.")
    data = cache.get("consent:" + nonce)
    if not data:
        raise ValidationError("This connection request expired. Start again in the agent.")
    return data


def decide(key, nonce, approved, scopes, vehicles):
    data = pending(nonce)
    params = data["params"]
    if not set(scopes) <= set(data["scopes"]):
        raise ValidationError("Unexpected agent permission.")
    if not cache.add("decided:" + nonce, True, timeout=605):
        raise ValidationError("This connection request has already been used.")
    response = {"iss": settings.MCP_ORIGIN, "state": params.pop("state", None)}
    if approved:
        code = secrets.token_urlsafe(32)
        grant = AgentGrant.objects.create(
            key=key,
            client=data["client"],
            label=data["label"],
            params=params,
            scopes=scopes,
            code=hashed(code),
            expires=timezone.now() + timedelta(minutes=2),
        )
        grant.vehicles.set(vehicles)
        response["code"] = code
    else:
        response["error"] = "access_denied"
    return construct_redirect_uri(params["redirect_uri"], **response)


def valid(grant):
    return (
        grant and grant.key.active and not grant.revoked and grant.params["resource"] == resource()
    )


@transaction.atomic
def issue(client_id, field, token, scopes=None):
    now = timezone.now()
    grant = (
        AgentGrant.objects.select_for_update()
        .filter(client=client_id, **{field: hashed(token)})
        .first()
    )
    if not valid(grant) or (grant.expires if field == "code" else grant.refresh_expires) <= now:
        raise TokenError(error="invalid_grant")
    if scopes is not None:
        if not set(scopes) <= set(grant.scopes):
            raise TokenError(error="invalid_scope")
        grant.scopes = scopes
    raw = secrets.token_urlsafe(32)
    refresh = secrets.token_urlsafe(32)
    grant.code = None
    grant.access = hashed(raw)
    grant.refresh = hashed(refresh)
    grant.expires = now + timedelta(hours=1)
    grant.refresh_expires = now + timedelta(days=30)
    grant.save()
    return OAuthToken(
        access_token=raw, refresh_token=refresh, expires_in=3600, scope=" ".join(grant.scopes)
    )


class Provider:
    @sync_to_async
    def get_client(self, client_id):
        item = AgentClient.objects.filter(pk=client_id).first()
        if item:
            return OAuthClientInformationFull.model_validate_json(
                vault().decrypt(bytes(item.metadata))
            )

    @sync_to_async
    def register_client(self, client_info):
        if not client_info.redirect_uris or len(client_info.redirect_uris) > 10:
            raise RegistrationError(error="invalid_redirect_uri")
        for url in client_info.redirect_uris:
            if (
                url.fragment
                or url.username
                or url.password
                or not url.host
                or (
                    url.scheme != "https"
                    and not (
                        url.scheme == "http" and url.host in ("localhost", "127.0.0.1", "[::1]")
                    )
                )
            ):
                raise RegistrationError(error="invalid_redirect_uri")
        metadata = client_info.model_dump_json().encode()
        if len(metadata) > 16000:
            raise RegistrationError(error="invalid_client_metadata")
        AgentClient.objects.create(pk=client_info.client_id, metadata=vault().encrypt(metadata))

    @sync_to_async
    def authorize(self, client, params):
        if params.resource and params.resource != resource():
            raise AuthorizeError(error="invalid_target")
        if not re.fullmatch("[A-Za-z0-9_-]{43}", params.code_challenge):
            raise AuthorizeError(error="invalid_request")
        nonce = secrets.token_urlsafe(32)
        params.resource = resource()
        requested = params.scopes or (client.scope or "").split()
        cache.set(
            "consent:" + nonce,
            {
                "client": client.client_id,
                "label": (client.client_name or "Unnamed client")[:200],
                "scopes": sorted(set(SCOPES) & set(requested)),
                "params": params.model_dump(mode="json"),
            },
            timeout=600,
        )
        return settings.WEB_ORIGIN + "/#settings/developer/" + nonce

    @sync_to_async
    def load_authorization_code(self, client, authorization_code):
        grant = AgentGrant.objects.filter(
            client=client.client_id, code=hashed(authorization_code)
        ).first()
        if valid(grant):
            return AuthorizationCode(
                code=authorization_code,
                client_id=grant.client,
                scopes=grant.scopes,
                expires_at=grant.expires.timestamp(),
                code_challenge=grant.params["code_challenge"],
                redirect_uri=grant.params["redirect_uri"],
                resource=resource(),
                redirect_uri_provided_explicitly=grant.params["redirect_uri_provided_explicitly"],
            )

    async def exchange_authorization_code(self, client, authorization_code):
        return await sync_to_async(issue)(client.client_id, "code", authorization_code.code)

    @sync_to_async
    def load_refresh_token(self, client, refresh_token):
        grant = AgentGrant.objects.filter(
            client=client.client_id, refresh=hashed(refresh_token)
        ).first()
        if valid(grant):
            return RefreshToken(
                token=refresh_token,
                scopes=grant.scopes,
                client_id=grant.client,
                resource=resource(),
                expires_at=int(grant.refresh_expires.timestamp()),
            )

    async def exchange_refresh_token(self, client, refresh_token, scopes):
        return await sync_to_async(issue)(client.client_id, "refresh", refresh_token.token, scopes)

    @sync_to_async
    def load_access_token(self, token):
        grant = AgentGrant.objects.filter(access=hashed(token), expires__gt=timezone.now()).first()
        if valid(grant):
            return AccessToken(
                token=token,
                client_id=grant.client,
                scopes=grant.scopes,
                subject=str(grant.key.user_id),
                resource=resource(),
                expires_at=int(grant.expires.timestamp()),
                claims={"iss": settings.MCP_ORIGIN},
            )

    @sync_to_async
    def revoke_token(self, token):
        field = "access" if isinstance(token, AccessToken) else "refresh"
        AgentGrant.objects.filter(client=token.client_id, **{field: hashed(token.token)}).update(
            revoked=timezone.now()
        )
