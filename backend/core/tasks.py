"""Recover missed deliveries from durable due dates. Broker messages contain IDs only."""

import logging
import time
import uuid
from datetime import timedelta

from celery import shared_task
from django.conf import settings
from django.db import transaction
from django.utils import timezone

from .models import City, Notification, Session, Ticket, Vehicle
from .providers import CHECKERS, IMPORTERS
from .snapshots import prepare, publish

log = logging.getLogger(__name__)


def enqueue(queryset, queue):
    # Claim at most a minute's work. Expired claims can safely be reissued.
    with transaction.atomic():
        targets = list(
            queryset.select_for_update(skip_locked=True).only("pk").order_by("next_check")[:20]
        )
        for target in targets:
            target.lease = uuid.uuid4()
            target.next_check = timezone.now() + timedelta(minutes=35)
            target.save(update_fields=["next_check", "lease"])
    for target in targets:
        refresh.apply_async(args=[queue, str(target.pk), str(target.lease)], queue=queue)


@shared_task
def dispatch():
    now = timezone.now()
    Session.objects.filter(expires_at__lte=now).delete()
    if settings.SYNC_PUBLIC:
        enqueue(City.objects.filter(pk__in=IMPORTERS, next_check__lte=now), "imports")
    if settings.ENABLE_CHECKS:
        enqueue(
            Vehicle.objects.filter(city_id__in=CHECKERS, next_check__lte=now, user__is_active=True),
            "checks",
        )


def reconcile(vehicle, rows):
    for row in rows:
        number = row["ticket_number"]
        ticket, created = Ticket.objects.get_or_create(
            vehicle=vehicle, number=number, defaults={"details": row}
        )
        if not created:
            if ticket.details == row:
                continue
            ticket.details = row
            ticket.save()
        Notification.objects.create(ticket=ticket, event="new" if created else "changed")


@shared_task
def refresh(queue, pk, claim):
    importing = queue == "imports"
    model = City if importing else Vehicle
    query = model.objects.filter(pk=pk, lease=claim)
    if importing and not settings.SYNC_PUBLIC:
        return
    if not importing:
        if not settings.ENABLE_CHECKS:
            return
        query = query.filter(user__is_active=True)
    target = query.first()
    if not target:
        return
    try:
        if importing:
            prepared = prepare(pk, IMPORTERS[pk]())
        else:
            # A single checks worker serializes searches across accounts.
            time.sleep(1.1)
            rows = CHECKERS[target.city_id](target.plate)
        with transaction.atomic():
            current = query.select_for_update(of=("self",)).first()
            if not current:
                return
            if importing:
                publish(pk, prepared, current.lease)
            else:
                reconcile(current, rows)
            now = timezone.now()
            interval = timedelta(days=1) if importing else timedelta(minutes=30)
            query.update(lease=None, last_success=now, next_check=now + interval, failures=0)
    except Exception as exc:
        delay = min(60, 2 ** min(6, target.failures + 1))
        query.update(
            lease=None,
            failures=target.failures + 1,
            next_check=timezone.now() + timedelta(minutes=delay),
        )
        # Remote payloads may include identifiers. Log only the exception type.
        log.error("%s job failed (%s), retry in %d min", queue, type(exc).__name__, delay)
