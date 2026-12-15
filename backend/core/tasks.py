"""Recover missed deliveries from durable due dates. Broker messages contain IDs only."""

import logging
import time
import uuid
from datetime import timedelta

from celery import shared_task
from django.conf import settings
from django.db import transaction
from django.utils import timezone

from .archive import synchronize
from .delivery import flush_deliveries, queue_event
from .developer import checks as manual
from .developer import hooks
from .developer.queries import ticket_data
from .models import City, Notification, PasswordChallenge, Session, Ticket, Vehicle
from .monitoring import MonitoredTask, State, expire_runs
from .partitions import maintain_archive
from .providers import CHECKERS, IMPORTERS, enabled_checkers, new_york_city, nyc_finance
from .schedule import next_night, nightly_window

log = logging.getLogger(__name__)


def enqueue(queryset, queue):
    # Claim at most a minute's work. Expired claims can safely be reissued.
    with transaction.atomic():
        targets = []
        fields = ["pk", "timezone"] if queue == "imports" else ["pk"]
        for target in (
            queryset.select_for_update(skip_locked=True).only(*fields).order_by("next_check")[:20]
        ):
            now = timezone.now()
            if queue == "imports" and not nightly_window(now, target.timezone):
                target.next_check = next_night(now, target.timezone)
                target.lease = None
                target.save(update_fields=["next_check", "lease"])
                continue
            targets.append(target)
            target.lease = uuid.uuid4()
            target.next_check = timezone.now() + timedelta(minutes=35)
            target.save(update_fields=["next_check", "lease"])
    for target in targets:
        refresh.apply_async(args=[queue, str(target.pk), str(target.lease)], queue=queue)
    return len(targets)


@shared_task(base=MonitoredTask, bind=True)
def dispatch(self):
    now = timezone.now()
    expire_runs(now)
    PasswordChallenge.objects.filter(expires_at__lte=now).delete()
    Session.objects.filter(expires_at__lte=now).delete()
    manual.maintain(now)
    imports = checks = 0
    if settings.SYNC_PUBLIC:
        imports = enqueue(City.objects.filter(pk__in=IMPORTERS, next_check__lte=now), "imports")
    if settings.ENABLE_CHECKS:
        checks = enqueue(
            Vehicle.objects.filter(
                city_id__in=enabled_checkers(), next_check__lte=now, user__is_active=True
            ),
            "checks",
        )
    self.outcome(State.SUCCESS, f"Queued {imports} imports and {checks} checks")


def reconcile(vehicle, rows):
    result = {"new": 0, "changed": 0, "changes": [], "truncated": False}
    for row in rows:
        number = row["ticket_number"]
        ticket, created = Ticket.objects.get_or_create(
            vehicle=vehicle, number=number, defaults={"details": row}
        )
        status_changed = any(
            ticket.details.get(field) != row.get(field) for field in ("status", "status_id")
        )
        status_event = status_changed
        balance_event = ticket.details.get("balance_cents") != row.get("balance_cents")
        if vehicle.city_id == new_york_city.CODE:
            status_changed |= ticket.details.get("balance_cents") != row.get("balance_cents")
        if not created:
            if ticket.details == row:
                continue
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


@shared_task(base=MonitoredTask, bind=True)
def refresh(self, queue, pk, claim):
    self.outcome(State.SKIPPED, "Disabled, inactive or superseded")
    importing = queue == "imports"
    requested = queue == "developer"
    if requested and not manual.begin(claim):
        return
    model = City if importing else Vehicle
    query = model.objects.filter(pk=pk, lease=claim)
    if importing and not settings.SYNC_PUBLIC:
        return
    if not importing:
        if not settings.ENABLE_CHECKS:
            return
        query = query.filter(user__is_active=True, city_id__in=enabled_checkers())
    target = query.defer("snapshot").first() if importing else query.first()
    if not target:
        return
    try:
        if importing:
            now = timezone.now()
            if not nightly_window(now, target.timezone):
                self.outcome(State.SKIPPED, "Outside the nightly import window")
                query.update(lease=None, next_check=next_night(now, target.timezone))
                return
            result = synchronize(pk, claim=claim)
            if result is not None:
                detail = "Saved archive batch for" if result.get("pending") else "Imported"
                self.outcome(State.SUCCESS, f"{detail} {target.code}")
            return
        interval = timedelta(hours=1)
        release = None
        options = {"state": target.state}
        if target.city_id == new_york_city.CODE:
            interval = timedelta(hours=6)
            release = nyc_finance.release_time()
            now = timezone.now()
            if target.source_updated_at and release < target.source_updated_at:
                raise ValueError("Stale NYC release")
            if (
                target.source_updated_at == release
                and target.last_success
                and (requested or now - target.last_success < timedelta(days=7))
            ):
                with transaction.atomic():
                    if (
                        query.update(lease=None, next_check=now + interval, failures=0)
                        and requested
                    ):
                        manual.finish(
                            claim,
                            "unchanged",
                            {
                                "last_success": target.last_success.isoformat(),
                                "source_updated_at": release.isoformat(),
                            },
                        )
                manual.observe(target.city_id, True)
                self.outcome(State.SKIPPED, "NYC release unchanged")
                return
            options["license_type"] = target.license_type
        time.sleep(1.1)
        rows = CHECKERS[target.city_id](target.plate, **options)
        with transaction.atomic():
            current = query.select_for_update(of=("self",)).first()
            if not current:
                return
            result = reconcile(current, rows)
            now = timezone.now()
            query.update(
                lease=None,
                last_success=now,
                source_updated_at=release,
                next_check=now + interval,
                failures=0,
            )
            if requested:
                from .developer.contracts import TicketInfo

                result["changes"] = [
                    TicketInfo(**ticket_data(t)).model_dump(mode="json") for t in result["changes"]
                ]
                result.update(
                    last_success=now.isoformat(),
                    source_updated_at=release.isoformat() if release else None,
                )
                manual.finish(claim, "succeeded", result)
        manual.observe(target.city_id, True)
        self.outcome(State.SUCCESS, f"Checked {len(rows)} tickets")
    except Exception as exc:
        if not importing:
            manual.observe(target.city_id, False)
        if requested:
            manual.finish(claim, "failed")
            self.outcome(State.FAILED, "On-demand check failed", exc)
            return
        delay = min(60, 2 ** min(6, target.failures + 1))
        updated = query.update(
            lease=None,
            failures=target.failures + 1,
            next_check=timezone.now() + timedelta(minutes=delay),
        )
        if updated:
            self.outcome(State.RETRY, f"Retry in {delay} min", exc)
        # Remote payloads may include identifiers. Log only the exception type.
        log.error("%s job failed (%s), retry in %d min", queue, type(exc).__name__, delay)


@shared_task(base=MonitoredTask)
def developer_delivery():
    hooks.flush()


@shared_task(base=MonitoredTask)
def maintain_partitions():
    maintain_archive()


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
