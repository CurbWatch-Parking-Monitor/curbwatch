"""Recover missed deliveries from durable due dates. Broker messages contain IDs only."""

import logging
import time
import uuid
from datetime import timedelta
from urllib.error import HTTPError

from celery import shared_task
from django.db import transaction
from django.db.models import Exists, OuterRef, Q
from django.utils import timezone

from . import plate_limits
from .analytics import prune_events
from .archive import synchronize
from .delivery import flush_deliveries, queue_event
from .developer import checks as manual
from .developer import hooks
from .developer.models import RequestedCheck
from .developer.queries import ticket_data
from .enrollment import extend_monitoring, monitoring_cities
from .friends import buddy, feed, stats
from .friends import service as friends
from .import_errors import ImportValidationError
from .models import (
    City,
    EmailChallenge,
    Notification,
    PasswordChallenge,
    Session,
    SignupChallenge,
    TaskRun,
    Ticket,
    Vehicle,
)
from .monitoring import MonitoredTask, State, expire_runs
from .partitions import maintain_archive
from .plate_checks import PlateLookup, claim_due
from .providers import (
    CHECKERS,
    IMPORTERS,
    STREET_MAPS,
    buffalo,
    montgomery,
    new_york_city,
    nyc_finance,
)
from .providers.issuers import officer_fields, ticket_details
from .providers.ticket_agencies import TICKET_ONLY
from .providers.ticket_diagnostics import review_registration
from .schedule import next_night, nightly_window
from .signup_verification import LIFETIME as SIGNUP_LIFETIME

log = logging.getLogger(__name__)


def enqueue_imports(queryset):
    # Apollo runs one import process. Reserve at most one more batch while
    # it works, so cities don't lose their claims waiting behind slow jobs.
    with transaction.atomic():
        targets = []
        capacity = (
            2 - City.objects.filter(lease__isnull=False, next_check__gt=timezone.now()).count()
        )
        if capacity <= 0:
            return 0
        for target in (
            queryset.select_for_update(skip_locked=True)
            .only("pk", "timezone", "admin_requested_at", "lease", "import_status")
            .order_by("next_check")[:20]
        ):
            now = timezone.now()
            if not target.admin_requested_at and not nightly_window(now, target.timezone):
                target.next_check = next_night(now, target.timezone)
                target.lease = None
                target.save(update_fields=["next_check", "lease"])
                continue
            targets.append(target)
            fields = ["next_check", "lease"]
            if target.lease:
                target.import_status = (
                    f"Previous claim expired without completion · {target.import_status}"[:255]
                )
                fields.append("import_status")
            target.lease = uuid.uuid4()
            target.next_check = timezone.now() + timedelta(minutes=35)
            target.save(update_fields=fields)
            if len(targets) >= capacity:
                break
    for target in targets:
        refresh.apply_async(args=["imports", str(target.pk), str(target.lease)], queue="imports")
    return len(targets)


def enqueue_recompute(now):
    # One imports worker. Limit outstanding recomputes and recover lost messages.
    cutoff = now - timedelta(minutes=35)
    with transaction.atomic():
        pending = City.objects.filter(recompute_requested_at__isnull=False)
        if pending.filter(recompute_queued_at__gt=cutoff).exists():
            return
        city = (
            pending.select_for_update(skip_locked=True)
            .filter(Q(lease__isnull=True) | Q(next_check__lte=now))
            .filter(Q(recompute_queued_at__isnull=True) | Q(recompute_queued_at__lte=cutoff))
            .only("recompute_requested_at")
            .order_by("recompute_requested_at")
            .first()
        )
        if not city:
            return
        city.recompute_queued_at = now
        city.save(update_fields=["recompute_queued_at"])
    recompute_map.apply_async(
        args=[city.pk, city.recompute_requested_at.isoformat()], queue="imports"
    )


@shared_task(base=MonitoredTask, bind=True)
def recompute_map(self, code, requested):
    from .atlas import rebuild_blocks

    target = City.objects.filter(pk=code, recompute_requested_at=requested)
    try:
        with transaction.atomic():
            city = target.select_for_update().defer("snapshot", "archive_state").first()
            if not city:
                self.outcome(State.SKIPPED, "Request superseded")
                return
            count = rebuild_blocks(city)
            target.update(recompute_requested_at=None, recompute_queued_at=None)
    except Exception:
        # Do not keep retrying an invalid map. A hard-killed worker instead
        # leaves its request outstanding for recovery after the lease expires.
        target.update(recompute_requested_at=None, recompute_queued_at=None)
        raise
    self.outcome(State.SUCCESS, f"Recomputed {count} blocks in {code}")


@shared_task(base=MonitoredTask, bind=True)
def dispatch(self):
    now = timezone.now()
    expire_runs(now)
    plate_limits.expire(now)
    PasswordChallenge.objects.filter(expires_at__lte=now).delete()
    SignupChallenge.objects.filter(created_at__lte=now - SIGNUP_LIFETIME).delete()
    EmailChallenge.objects.filter(expires_at__lte=now).delete()
    Session.objects.filter(expires_at__lte=now).delete()
    friends.expire(now)
    prune_events(now)
    buddy.expire(now)
    manual.maintain(now)
    enqueue_recompute(now)
    imports = enqueue_imports(
        City.objects.filter(
            Q(pk__in=IMPORTERS) | Q(pk__in=STREET_MAPS, admin_requested_at__isnull=False),
            next_check__lte=now,
            recompute_requested_at__isnull=True,
        )
    )
    extend_monitoring(monitoring_cities(), now)
    claims = claim_due(
        Vehicle.objects.filter(city_id__in=CHECKERS, next_check__lte=now, user__is_active=True),
        now,
    )
    for pk, lease in claims:
        refresh.apply_async(args=["checks", str(pk), str(lease)], queue="checks")
    checks = len(claims)
    self.outcome(State.SUCCESS, f"Queued {imports} imports and {checks} checks")


def reconcile(vehicle, rows):
    # The worker holds this enrollment's row lock for the whole reconciliation.
    # Load a county history once, including when hundreds of unchanged tickets
    # are returned together. The parser has already checked unique numbers.
    saved = None
    if vehicle.city_id in (montgomery.CODE, *TICKET_ONLY) and rows:
        saved = {t.number: t for t in Ticket.objects.filter(vehicle=vehicle).order_by()}
        if not saved and not vehicle.last_success:
            tickets = Ticket.objects.bulk_create(
                [
                    Ticket(
                        vehicle=vehicle,
                        number=row["ticket_number"],
                        details=ticket_details(row),
                        **officer_fields(row),
                    )
                    for row in rows
                ],
                batch_size=500,
            )
            if vehicle.notifications_enabled:
                Notification.objects.bulk_create(
                    [Notification(ticket=ticket, event="new") for ticket in tickets], batch_size=500
                )
            # Only the developer check receipt has a 50-change preview limit.
            return dict(
                new=len(tickets), changed=0, changes=tickets[:50], truncated=len(tickets) > 50
            )
    result = {"new": 0, "changed": 0, "changes": [], "truncated": False}
    for source in rows:
        row = ticket_details(source)
        identifiers = officer_fields(source)
        number = row["ticket_number"]
        if saved is not None and number in saved:
            ticket, created = saved[number], False
        else:
            ticket, created = Ticket.objects.get_or_create(
                vehicle=vehicle, number=number, defaults={"details": row, **identifiers}
            )
        status_changed = any(
            ticket.details.get(field) != row.get(field) for field in ("status", "status_id")
        )
        status_event = status_changed
        balance_event = ticket.details.get("balance_cents") != row.get("balance_cents")
        if vehicle.city_id in (new_york_city.CODE, montgomery.CODE, buffalo.CODE, *TICKET_ONLY):
            status_changed |= ticket.details.get("balance_cents") != row.get("balance_cents")
        if not created:
            changed = {k: v for k, v in identifiers.items() if getattr(ticket, k) != v}
            if ticket.details == row:
                # Metadata corrections alone must not create a ticket change or alert.
                if changed:
                    Ticket.objects.filter(pk=ticket.pk).update(**changed)
                continue
            for field, value in changed.items():
                setattr(ticket, field, value)
            ticket.details = row
            ticket.save()
        result["new" if created else "changed"] += 1
        if len(result["changes"]) < 50:
            result["changes"].append(ticket)
        else:
            result["truncated"] = True
        if vehicle.last_success:
            if created:
                hooks.emit(vehicle, "ticket.created", ticket.public_id)
                feed.new_ticket(vehicle, ticket)
            else:
                if status_event:
                    hooks.emit(vehicle, "ticket.status_changed", ticket.public_id)
                if balance_event:
                    hooks.emit(vehicle, "ticket.balance_changed", ticket.public_id)
        if not vehicle.notifications_enabled:
            continue
        item = Notification.objects.create(ticket=ticket, event="new" if created else "changed")
        # Initial lookup establishes a baseline, not a burst of historical alerts.
        if vehicle.last_success and (created or status_changed):
            queue_event(
                vehicle.user, "new_ticket" if created else "ticket_status", notification=item
            )
    return result


def import_error(exc):
    # Report the failing code location even for an opaque provider exception.
    # Never echo arbitrary exception text, URLs, credentials or ticket data.
    location = ""
    tb = exc.__traceback__
    while tb:
        module = tb.tb_frame.f_globals.get("__name__", "")
        if module.startswith("core."):
            location = f"{module.split('.')[-1]}.{tb.tb_frame.f_code.co_name}:{tb.tb_lineno}"
        tb = tb.tb_next
    reason = type(exc).__name__
    if isinstance(exc, HTTPError):
        reason += f" {exc.code}"
    elif isinstance(exc, ImportValidationError):
        reason += f" {exc}"
    return f"{reason} ({location})" if location else reason


def retry_later(task, query, target, exc):
    delay = min(60, 2 ** min(6, target.failures + 1))
    if isinstance(target, City):
        detail = f"{target.import_status} · {import_error(exc)} · retry in {delay} min"[:255]
        if query.update(
            lease=None,
            failures=target.failures + 1,
            next_check=timezone.now() + timedelta(minutes=delay),
            import_status=detail,
        ):
            task.outcome(State.RETRY, detail, exc)
            log.error("Import failed: %s", detail)
        return
    if query.update(
        lease=None,
        failures=target.failures + 1,
        next_check=timezone.now() + timedelta(minutes=delay),
    ):
        task.outcome(State.RETRY, f"Retry in {delay} min", exc)
    # Remote payloads may include identifiers. Log only the exception type.
    log.error("Refresh failed (%s), retry in %d min", type(exc).__name__, delay)


def refresh_import(task, pk, claim):
    query = City.objects.filter(pk=pk, lease=claim)
    target = query.only("timezone", "admin_requested_at", "failures", "import_status").first()
    if not target:
        return
    try:
        now = timezone.now()
        full = target.admin_requested_at is not None
        if not full and not nightly_window(now, target.timezone):
            task.outcome(State.SKIPPED, "Outside the nightly import window")
            query.update(lease=None, next_check=next_night(now, target.timezone))
            return

        # Renew at execution, not just at dispatch. Persist the stage before
        # expensive work so even a hard worker kill leaves a useful run.
        previous = target.import_status

        def progress(stage):
            target.import_status = f"{pk} · {stage}"[:255]
            if not target.failures and not previous.startswith("Previous claim expired"):
                query.update(import_status=target.import_status)
            if run := getattr(task.request, "run_pk", None):
                TaskRun.objects.filter(pk=run).update(summary=target.import_status)

        progress("Checking source and inventory")
        if not query.update(next_check=now + timedelta(minutes=35)):
            return
        result = synchronize(pk, claim=claim, full=full, progress=progress)
        if result is not None:
            if result.get("pending"):
                detail = "Saved full import batch for" if full else "Saved archive batch for"
            else:
                detail = "Completed full import for" if full else "Imported"
            label = result.get("batch", "")
            task.outcome(State.SUCCESS, f"{detail} {target.code} {label}".rstrip()[:255])
    except Exception as exc:
        retry_later(task, query, target, exc)


def needs_lookup(vehicle, release, requested, now):
    if release and vehicle.source_updated_at and release < vehicle.source_updated_at:
        return False
    if vehicle.admin_requested_at:
        return True
    if release is None or vehicle.source_updated_at != release or not vehicle.last_success:
        return True
    return not requested and now - vehicle.last_success >= timedelta(days=7)


@transaction.atomic
def save_check(query, rows, release, requested, now):
    # Re-read under the original claim: removal, a replaced lease or a notification
    # preference change while the provider was answering must take effect here.
    current = query.select_for_update(of=("self",)).first()
    if not current:
        return
    if release and current.source_updated_at and release < current.source_updated_at:
        raise ValueError("Stale NYC release")
    interval = timedelta(hours=6 if current.city_id == new_york_city.CODE else 1)
    updates = dict(lease=None, next_check=now + interval, failures=0, admin_requested_at=None)
    if not needs_lookup(current, release, requested, now):
        query.update(**updates)
        if requested:
            manual.finish(
                current.lease,
                "unchanged",
                dict(
                    last_success=current.last_success.isoformat(),
                    source_updated_at=release.isoformat(),
                ),
            )
        return
    if rows is None:
        raise ValueError("Missing lookup result")
    result = reconcile(current, rows)
    stats.record_check(current, now)
    query.update(**updates, last_success=now, source_updated_at=release)
    if requested:
        from .developer.contracts import TicketInfo

        result["changes"] = [
            TicketInfo(**ticket_data(t)).model_dump(mode="json") for t in result["changes"]
        ]
        result.update(
            last_success=now.isoformat(),
            source_updated_at=release.isoformat() if release else None,
        )
        manual.finish(current.lease, "succeeded", result)


def refresh_group(task, lookup, matches, claim, requested):
    # A separately queued on-demand check may already hold a different claim for
    # this same provider request. Each such job still needs its own authorization.
    jobs = RequestedCheck.objects.filter(pk=OuterRef("lease"), vehicle_id=OuterRef("pk"))
    pending = matches.filter(lease__isnull=False).annotate(requested=Exists(jobs)).order_by("pk")
    claimed = list(pending)
    if not any(v.lease == claim and v.requested == requested for v in claimed):
        return
    targets = [v for v in claimed if not v.requested or manual.begin(v.lease)]
    if not targets:
        return

    rows = release = failure = None
    now = timezone.now()
    try:
        options = {"state": targets[0].state}
        if lookup.city == new_york_city.CODE:
            release = nyc_finance.release_time()
            options["license_type"] = lookup.license_type
        candidate = next((v for v in targets if needs_lookup(v, release, v.requested, now)), None)
        if candidate:
            time.sleep(1.1)
            # Associate a matching diagnostic with one due registration locally.
            # Keep the registration out of Sentry.
            with review_registration(candidate):
                rows = CHECKERS[lookup.city](lookup.plate, **options)
            now = timezone.now()
    except Exception as exc:
        failure = exc

    manual.observe(lookup.city, failure is None)
    if rows is not None or failure is not None:
        # The scheduler takes our advisory lock. An API job on a different
        # subscription can still arrive during I/O. Never adopt a replacement lease.
        arrivals = pending.filter(requested=True).exclude(pk__in=[v.pk for v in claimed])
        targets.extend(v for v in arrivals if manual.begin(v.lease))
    if rows is None:
        task.outcome(State.SKIPPED, "NYC release unchanged")
    else:
        task.outcome(State.SUCCESS, f"Checked {len(rows)} tickets for {len(targets)} subscriptions")

    for target in targets:
        requested = target.requested
        query = matches.filter(pk=target.pk, user_id=target.user_id, lease=target.lease)
        error = failure
        if error is None or not needs_lookup(target, release, requested, now):
            try:
                save_check(query, rows, release, requested, now)
                continue
            except Exception as exc:
                error = exc
        with transaction.atomic():
            active = query.select_for_update(of=("self",)).first()
            if active:
                stats.record_check(active, now, success=False)
        if requested:
            manual.finish(target.lease, "failed")
            task.outcome(State.FAILED, "On-demand check failed", error)
        else:
            retry_later(task, query, target, error)


@shared_task(base=MonitoredTask, bind=True)
def refresh(self, queue, pk, claim):
    self.outcome(State.SKIPPED, "Inactive or superseded")
    if queue == "imports":
        return refresh_import(self, pk, claim)
    active = Vehicle.objects.filter(user__is_active=True, city_id__in=CHECKERS)
    # A scheduled job survives deletion of its representative subscription.
    candidates = active.filter(lease=claim)
    if queue == "developer":
        candidates = candidates.filter(pk=pk)
    target = candidates.first()
    if not target:
        return
    lookup = PlateLookup.for_vehicle(target)
    with lookup.lock():
        refresh_group(self, lookup, lookup.matching(active), target.lease, queue == "developer")


@shared_task(base=MonitoredTask)
def developer_delivery():
    hooks.flush()


@shared_task(base=MonitoredTask)
def maintain_partitions():
    from .atlas import prune

    maintain_archive()
    prune()


@shared_task(base=MonitoredTask, bind=True)
def deliver(self):
    from .webpush import flush_reminders

    flush_reminders()
    counts = flush_deliveries()
    summary = ", ".join(f"{count} {state}" for state, count in counts.items())
    state = (
        State.FAILED if counts["failed"] else State.RETRY if counts["pending"] else State.SUCCESS
    )
    self.outcome(state, summary or "No deliveries due")


@shared_task
def social_activity():
    feed.publish()
