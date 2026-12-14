"""One authority for REST and delegated MCP calls."""

import math
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta

from django.conf import settings
from django.core.cache import cache
from django.db import transaction
from django.utils import timezone
from redis import RedisError

from core.auth import digest

from .models import AgentGrant, DeveloperKey, DeveloperPlan, Usage

SCOPES = ("activity:read", "vehicles:read", "tickets:read", "checks:run")


class Problem(Exception):
    def __init__(self, status, code, detail, **extra):
        super().__init__(code)
        self.status = status
        self.data = {"code": code, "detail": detail, **extra}


def missing():
    return Problem(404, "not_found", "No matching record or coverage.")


def unauthorized():
    return Problem(401, "unauthorized", "A valid developer credential is required.")


@dataclass
class Access:
    key: DeveloperKey
    agent: AgentGrant | None = None

    @property
    def scopes(self):
        allowed = set(self.key.scopes)
        if self.agent:
            allowed.intersection_update(self.agent.scopes)
        return allowed

    def vehicles(self):
        qs = self.key.vehicles.filter(user_id=self.key.user_id)
        if self.agent:
            qs = qs.filter(pk__in=self.agent.vehicles.values("pk"))
        return qs

    def vehicle(self, pk, lock=False):
        qs = self.vehicles()
        if lock:
            qs = qs.select_for_update(of=("self",))
        v = qs.filter(pk=pk).first()
        if v is None:
            raise missing()
        return v


def authenticate(raw, agent=False):
    if not raw or len(raw) > 160:
        raise unauthorized()
    fingerprint = digest(raw.encode())
    if agent:
        grant = (
            AgentGrant.objects.select_related("key__user")
            .filter(
                access=fingerprint,
                expires__gt=timezone.now(),
                revoked=None,
                params__resource=settings.MCP_ORIGIN + "/mcp",
            )
            .first()
        )
        key = grant.key if grant else None
    else:
        grant = None
        key = DeveloperKey.objects.select_related("user").filter(digest=fingerprint).first()
    if not key or not key.active:
        raise unauthorized()
    return Access(key, grant)


def plan_for(user_id):
    return DeveloperPlan.objects.filter(user_id=user_id).first() or DeveloperPlan(user_id=user_id)


def throttle(user_id, plan):
    name = f"developer-rate:{user_id}"
    ms = math.ceil(1000 / max(1, plan.requests_per_second))
    try:
        if settings.CACHES["default"]["BACKEND"].endswith("RedisCache"):
            client = cache._cache.get_client(name, write=True)
            admitted = client.set(name, 1, nx=True, px=ms)
        else:
            admitted = cache.add(name, 1, timeout=ms / 1000)
    except RedisError as exc:
        raise Problem(503, "temporarily_unavailable", "Try again later.") from exc
    if not admitted:
        raise Problem(
            429, "rate_limit_exceeded", "Space requests across REST and MCP.", retry_after=1
        )


def month(now):
    return now.astimezone(UTC).date().replace(day=1)


def usage_info(plan, row):
    start = row.month
    reset = datetime.combine((start + timedelta(days=32)).replace(day=1), datetime.min.time(), UTC)

    def bucket(limit, used, pending=0):
        return dict(
            limit=limit, used=used, pending=pending, remaining=max(0, limit - used - pending)
        )

    return {
        "plan": plan.name,
        "requests_per_second": plan.requests_per_second,
        "webhook_destinations": plan.webhook_destinations,
        "reset_at": reset.isoformat(),
        "reads": bucket(plan.monthly_reads, row.reads),
        "checks": bucket(plan.monthly_checks, row.checks, row.pending),
    }


def require_capacity(plan, row, bucket):
    info = usage_info(plan, row)
    if not info[bucket]["remaining"]:
        wait = math.ceil(
            (datetime.fromisoformat(info["reset_at"]) - timezone.now()).total_seconds()
        )
        raise Problem(
            429,
            "monthly_quota_exceeded",
            "Monthly allowance reached.",
            bucket=bucket,
            retry_after=max(1, wait),
            **info,
        )


@transaction.atomic
def perform(access, op, args, plan):
    # Serialize reservations with increments, including the first request in a new month.
    now = timezone.now()
    key = DeveloperKey.objects.select_for_update().filter(pk=access.key.pk, revoked=None).first()
    if not key or not key.active:
        raise unauthorized()
    if access.agent:
        # Rotation or narrowing can race with an already authenticated tool call.
        if not AgentGrant.objects.filter(
            pk=access.agent.pk, access=access.agent.access, revoked=None, expires__gt=now
        ).exists():
            raise unauthorized()
    if not set(op.scopes) <= access.scopes:
        raise Problem(403, "missing_scope", "Required permissions: " + ", ".join(op.scopes))
    # The active key serializes developer calls. Workers lock vehicle before usage.
    row, _ = Usage.objects.get_or_create(user_id=key.user_id, month=month(now))
    if op.cost == "read":
        require_capacity(plan, row, "reads")
    result = op.run(access, args, plan, row)
    if op.cost == "read":
        row.reads += 1
        row.save(update_fields=["reads"])
    key.last_used = now
    key.save(update_fields=["last_used"])
    return op.output.model_validate(result).model_dump(mode="json", exclude_unset=True), usage_info(
        plan, row
    )
