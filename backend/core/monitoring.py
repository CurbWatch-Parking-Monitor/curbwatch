"""Record worker executions without retaining arguments, results or exception text."""

import logging
from datetime import timedelta

import sentry_sdk
from celery import Task, states
from django.db import DatabaseError, transaction
from django.utils import timezone
from kombu.exceptions import KombuError

from config import app

from .models import TaskRun

log = logging.getLogger(__name__)
State = TaskRun.State


def expire_runs(now):
    try:
        with transaction.atomic():
            # The worker hard limit is 26 minutes. A killed worker cannot report completion.
            TaskRun.objects.filter(
                state=State.RUNNING, started_at__lt=now - timedelta(hours=1)
            ).update(state=State.INTERRUPTED)
            TaskRun.objects.filter(started_at__lt=now - timedelta(days=7)).delete()
    except DatabaseError:
        log.warning("Could not prune Celery history")


class MonitoredTask(Task):
    def before_start(self, task_id, args, kwargs):
        try:
            with transaction.atomic():
                self.request.run_pk = TaskRun.objects.create(
                    task_id=task_id,
                    task=self.name,
                    worker=self.request.hostname or "",
                    queue=(self.request.delivery_info or {}).get("routing_key")
                    or self.app.conf.task_default_queue,
                ).pk
        except DatabaseError:
            log.warning("Could not record task start for %s", self.name)

    def outcome(self, state, summary="", error=None):
        self.request.outcome = (state, summary, type(error).__name__[:128] if error else "")

    def after_return(self, status, retval, task_id, args, kwargs, einfo):
        if status != states.SUCCESS:
            self.outcome(State.FAILED, error=retval)
        state, summary, error = getattr(self.request, "outcome", (State.SUCCESS, "", ""))
        sentry_sdk.metrics.count(
            "curbwatch.tasks.completed", 1, attributes={"task": self.name, "outcome": str(state)}
        )
        pk = getattr(self.request, "run_pk", None)
        if pk is None:
            return
        try:
            with transaction.atomic():
                TaskRun.objects.filter(pk=pk).update(
                    state=state, summary=summary, error_type=error, finished_at=timezone.now()
                )
        except DatabaseError:
            log.warning("Could not record task completion for %s", self.name)


def inspect_workers():
    """Request only worker inventory and task lists, never render raw replies."""
    workers = {}

    def worker(name):
        return workers.setdefault(name, {"queues": None, "tasks": [], "replies": 0})

    try:
        with app.connection_for_read(connect_timeout=2) as connection:
            connection.ensure_connection(max_retries=0)
            inspect = app.control.inspect(timeout=1, connection=connection)
            for name, queues in (inspect.active_queues() or {}).items():
                row = worker(name)
                row["queues"] = [q["name"] for q in queues]
                row["replies"] += 1
            for state, query in (
                ("Active", inspect.active),
                ("Reserved", inspect.reserved),
                ("Scheduled", inspect.scheduled),
            ):
                for name, tasks in (query() or {}).items():
                    row = worker(name)
                    row["replies"] += 1
                    for entry in tasks:
                        task = entry.get("request", entry)
                        row["tasks"].append((state, task["name"], task["id"], entry.get("eta")))
    except (KombuError, OSError, TimeoutError, KeyError, TypeError, ValueError):
        log.warning("Celery inspection unavailable or incomplete")
    return workers
