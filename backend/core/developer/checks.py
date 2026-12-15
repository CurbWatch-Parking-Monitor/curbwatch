"""Coordinate manual checks with the scheduler's existing vehicle lease."""

from datetime import timedelta

from django.conf import settings
from django.core.cache import cache
from django.db import transaction
from django.db.models import F
from django.utils import timezone

from core.auth import digest
from core.models import Vehicle
from core.providers import enabled_checkers

from .access import Problem, missing, require_capacity
from .hooks import emit
from .models import RequestedCheck, Usage

TTL = timedelta(hours=24)
LEASE = timedelta(minutes=35)
COOLDOWN = timedelta(minutes=10)


def accepting(city):
    return (
        settings.DEVELOPER_CHECKS
        and settings.ENABLE_CHECKS
        and city in enabled_checkers()
        and ("*" in settings.DEVELOPER_CHECK_CITIES or city in settings.DEVELOPER_CHECK_CITIES)
    )


def provider_status(city):
    if not settings.ENABLE_CHECKS or city not in enabled_checkers():
        return {"provider": "disabled", "observed_at": None}
    return cache.get("developer-health:" + city) or {"provider": "unknown", "observed_at": None}


def observe(city, success):
    from redis.exceptions import RedisError

    try:
        cache.set(
            "developer-health:" + city,
            dict(
                provider="available" if success else "degraded",
                observed_at=timezone.now().isoformat(),
            ),
            timeout=7200,
        )
    except RedisError:
        pass  # Health reporting must never interfere with automatic monitoring.


def serialize(job, access):
    data = dict(job.result)
    if "tickets:read" not in access.scopes:
        data.pop("changes", None)
    return dict(
        id=job.pk,
        vehicle=job.vehicle_id,
        state=job.state,
        created=job.created,
        finished=job.finished,
        poll_after_seconds=0 if job.finished else 5,
        **data,
    )


def get_check(access, args, *_):
    job = RequestedCheck.objects.filter(
        pk=args.id, vehicle__in=access.vehicles(), created__gt=timezone.now() - TTL
    ).first()
    if not job:
        raise missing()
    return serialize(job, access)


def request_check(access, args, plan, usage):
    now = timezone.now()
    fingerprint = digest(f"{access.key.user_id}:{args.idempotency_key}".encode())
    jobs = RequestedCheck.objects.filter(created__gt=now - TTL)
    existing = jobs.filter(fingerprint=fingerprint).first()
    if existing:
        if existing.vehicle_id != args.id:
            raise Problem(409, "idempotency_conflict", "Choose a new idempotency key.")
        access.vehicle(args.id)
        return serialize(existing, access)
    vehicle = access.vehicle(args.id, lock=True)
    if not accepting(vehicle.city_id):
        raise Problem(503, "checks_unavailable", "Checks are disabled for this city.")
    if job := jobs.filter(vehicle=vehicle, finished=None).first():
        return serialize(job, access)
    if vehicle.lease or vehicle.admin_requested_at:
        raise Problem(409, "check_in_progress", "A scheduled check is in progress.", retry_after=60)
    if jobs.filter(vehicle=vehicle, created__gt=now - COOLDOWN).exists():
        raise Problem(429, "vehicle_cooldown", "Allow ten minutes between checks.", retry_after=600)
    # A worker may have settled a different vehicle while we waited for this one.
    usage.refresh_from_db(from_queryset=Usage.objects.select_for_update())
    require_capacity(plan, usage, "checks")
    # A global safety budget also counts unsuccessful attempts which can cost money.
    from django.db import connection

    with connection.cursor() as cursor:
        cursor.execute("SELECT pg_advisory_xact_lock(731015)")
    if (
        jobs.filter(created__gte=now.replace(hour=0, minute=0, second=0, microsecond=0)).count()
        >= settings.DEVELOPER_DAILY_CHECKS
    ):
        raise Problem(503, "checks_paused", "Daily provider budget reached.")
    job = RequestedCheck.objects.create(
        usage=usage,
        key=access.key,
        agent=access.agent,
        vehicle=vehicle,
        fingerprint=fingerprint,
        previous_due=vehicle.next_check,
    )
    usage.pending += 1
    usage.save(update_fields=["pending"])
    vehicle.lease = job.pk
    vehicle.next_check = now + LEASE
    vehicle.save(update_fields=["lease", "next_check"])
    transaction.on_commit(lambda: send_job(job), robust=True)
    return serialize(job, access)


def send_job(job):
    from core.tasks import refresh

    refresh.apply_async(
        args=["developer", str(job.vehicle_id), str(job.pk)], queue="checks", retry=False
    )


def authorized(job):
    return bool(
        job.vehicle_id
        and settings.ENABLE_CHECKS
        and job.vehicle.city_id in enabled_checkers()
        and job.key.active
        and "checks:run" in job.key.scopes
        and job.key.vehicles.filter(pk=job.vehicle_id, user_id=job.key.user_id).exists()
        and (
            not job.agent_id
            or (
                not job.agent.revoked
                and "checks:run" in job.agent.scopes
                and job.agent.refresh_expires
                and job.agent.refresh_expires > timezone.now()
                and job.agent.vehicles.filter(pk=job.vehicle_id).exists()
            )
        )
    )


def lock_job(claim):
    # Worker, timeout and cancellation paths must all lock vehicle → job → usage.
    vehicle_id = RequestedCheck.objects.filter(pk=claim).values("vehicle_id")[:1]
    Vehicle.objects.select_for_update().filter(pk=vehicle_id).only("pk").first()
    return RequestedCheck.objects.select_for_update().filter(pk=claim, finished=None).first()


@transaction.atomic
def begin(claim):
    job = lock_job(claim)
    if not job or job.state != "queued":
        return False
    if not authorized(job) or job.vehicle.lease != job.pk:
        finish(claim, "cancelled")
        return False
    job.state = "running"
    job.save(update_fields=["state"])
    return True


@transaction.atomic
def finish(claim, state, result=None):
    job = lock_job(claim)
    if not job:
        return
    job.state = state
    job.finished = timezone.now()
    job.result = result or {}
    job.save(update_fields=["state", "finished", "result"])
    Usage.objects.filter(pk=job.usage_id).update(
        pending=F("pending") - 1, checks=F("checks") + int(state == "succeeded")
    )
    Vehicle.objects.filter(pk=job.vehicle_id, lease=claim).update(
        lease=None, next_check=job.previous_due
    )
    if state != "cancelled" and job.vehicle_id:
        emit(
            job.vehicle,
            "vehicle.check_failed" if state == "failed" else "vehicle.check_completed",
            job.pk,
        )


def maintain(now):
    for job in RequestedCheck.objects.filter(finished=None):
        if not authorized(job):
            finish(job.pk, "cancelled")
        elif job.created <= now - LEASE:
            finish(job.pk, "failed")
        elif job.state == "queued" and job.created < now - timedelta(seconds=30):
            send_job(job)
    RequestedCheck.objects.filter(created__lte=now - TTL, finished__isnull=False).delete()
