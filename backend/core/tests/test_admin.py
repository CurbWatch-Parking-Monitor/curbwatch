import uuid
from datetime import timedelta
from unittest.mock import patch

from django.contrib.auth.models import Permission
from django.test import TestCase, override_settings
from django.urls import reverse
from django.utils import timezone

from core.archive import synchronize
from core.models import (
    Block,
    City,
    Delivery,
    DriverSettings,
    GarageCar,
    Notification,
    PublicViolation,
    PushDevice,
    Session,
    Stay,
    TaskRun,
    Ticket,
    User,
    Vehicle,
)
from core.monitoring import expire_runs
from core.snapshots import prepare, publish
from core.tasks import deliver, maintain_partitions, refresh

from .test_api import CODE, PROFILE, fixture
from .test_archive import mock_feed


class AdminViews(TestCase):
    @classmethod
    def setUpTestData(cls):
        publish(CODE, prepare(CODE, fixture()))
        with mock_feed():
            synchronize(CODE)
        cls.admin = User.objects.create_superuser(**PROFILE)
        cls.owner = User.objects.create_user(**(PROFILE | {"email": "driver@example.invalid"}))
        DriverSettings.objects.create(user=cls.owner)
        GarageCar.objects.create(user=cls.owner, plate="DEMO123", state="NY")
        vehicle = Vehicle.objects.create(user=cls.owner, city_id=CODE, state="NY", plate="DEMO123")
        ticket = Ticket.objects.create(
            vehicle=vehicle, number="PRIVATE1", details={"status": "Open", "balance_cents": 1234}
        )
        Notification.objects.create(ticket=ticket, event="new")
        Stay.objects.create(
            user=cls.owner,
            city_id=CODE,
            client_id=uuid.uuid4(),
            start=timezone.now(),
            hours=2,
            latitude=43,
            longitude=-76,
            location_source="gps",
        )
        session = Session.objects.create(
            user=cls.owner,
            digest="secret-digest",
            password_tag="secret-tag",
            expires_at=timezone.now() + timedelta(hours=1),
        )
        device = PushDevice.objects.create(session=session, platform="ios", token="secret-token")
        Delivery.objects.create(user=cls.owner, device=device, event="new_ticket")
        TaskRun.objects.create(task_id="abc", task="demo", queue="checks", worker="worker1")

    def setUp(self):
        self.client.force_login(self.admin)

    def test_lists_search_details_and_view_only_protection(self):
        self.owner.is_staff = True
        self.owner.save()
        self.owner.user_permissions.set(Permission.objects.filter(codename__startswith="view_"))
        self.client.force_login(self.owner)
        index = self.client.get(reverse("admin:index"))
        for model, search in (
            (City, ""),
            (Block, "Example"),
            (Stay, "driver"),
            (PublicViolation, "TEST-2"),
            (Vehicle, "demo123"),
            (GarageCar, "demo123"),
            (DriverSettings, "driver"),
            (Ticket, "driver"),
            (Notification, "PRIVATE1"),
            (PushDevice, "driver"),
            (Delivery, "driver"),
            (TaskRun, "abc"),
        ):
            with self.subTest(model=model):
                base = f"admin:core_{model._meta.model_name}_"
                url = reverse(base + "changelist")
                self.assertContains(index, url)
                results = self.client.get(url, {"q": search})
                self.assertEqual(results.status_code, 200)
                self.assertGreater(results.context["cl"].result_count, 0)
                if model == Ticket:
                    self.assertContains(results, "$12.34")
                if model == TaskRun:
                    self.assertContains(results, reverse("admin:core_taskrun_workers"))
                pk = model.objects.first().pk
                detail = reverse(base + "change", args=[pk])
                page = self.client.get(detail)
                self.assertEqual(page.status_code, 200)
                for response in [results, page]:
                    for value in ("secret-tag", "secret-token", "secret-digest"):
                        self.assertNotContains(response, value)
                for action in ("change", "delete", "add"):
                    link = reverse(base + action, args=[] if action == "add" else [pk])
                    self.assertEqual(self.client.post(link).status_code, 403)

    def test_user_links_filter_related_records(self):
        Vehicle.objects.create(user=self.admin, city_id=CODE, state="NY", plate="OTHER")
        response = self.client.get(reverse("admin:core_user_change", args=[self.owner.pk]))
        self.assertEqual(len(response.context["related_records"]), 8)
        for label, url in response.context["related_records"]:
            with self.subTest(label=label):
                self.assertContains(response, url)
                page = self.client.get(url)
                self.assertEqual(page.status_code, 200)
                self.assertEqual(page.context["cl"].result_count, 1)
                self.assertNotContains(page, "OTHER")

    def test_related_records_and_filters(self):
        for model, counts in ((City, [1, 9]), (Vehicle, [1]), (Ticket, [1])):
            instance = model.objects.get()
            detail = reverse(f"admin:core_{model._meta.model_name}_change", args=[instance.pk])
            response = self.client.get(detail)
            links = response.context["related_records"]
            self.assertEqual(len(links), len(counts))
            for (_, url), count in zip(links, counts, strict=True):
                page = self.client.get(url)
                self.assertEqual(page.status_code, 200)
                self.assertEqual(page.context["cl"].result_count, count)
        url = reverse("admin:core_ticket_changelist")
        self.assertEqual(
            self.client.get(url, {"vehicle__city__code__exact": CODE}).status_code, 200
        )
        url = reverse("admin:core_pushdevice_changelist")
        self.assertEqual(self.client.get(url, {"token__startswith": "secret"}).status_code, 400)

    @patch("core.admin.inspect_workers")
    def test_staff_need_the_specific_view_permission(self, inspect):
        self.owner.is_staff = True
        self.owner.save()
        self.client.force_login(self.owner)
        url = reverse("admin:core_taskrun_workers")
        self.assertEqual(self.client.get(url).status_code, 403)
        inspect.assert_not_called()
        self.owner.user_permissions.add(Permission.objects.get(codename="view_taskrun"))
        inspect.return_value = {}
        self.assertContains(self.client.get(url), "No workers replied")
        self.assertEqual(self.client.get(reverse("admin:core_vehicle_changelist")).status_code, 403)

    @patch("core.monitoring.app")
    def test_worker_inspection_is_sanitized_and_handles_outage(self, app):
        inspect = app.control.inspect.return_value
        task = {"name": "refresh", "id": "task1", "args": ["secret"], "kwargs": {"token": "secret"}}
        inspect.active_queues.return_value = {"worker1": [{"name": "imports"}]}
        inspect.active.return_value = {"worker1": [task]}
        inspect.reserved.return_value = {"worker1": [task]}
        inspect.scheduled.return_value = {"worker1": [{"eta": "tomorrow", "request": task}]}
        url = reverse("admin:core_taskrun_workers")
        response = self.client.get(url)
        for text in [
            "worker1",
            "imports",
            "Active",
            "Reserved",
            "Scheduled",
            "tomorrow",
            "task1",
            "core.tasks.dispatch",
        ]:
            self.assertContains(response, text)
        self.assertNotContains(response, "secret")
        app.connection_for_read.side_effect = OSError("secret")
        with self.assertLogs("core.monitoring"):
            response = self.client.get(url)
        self.assertContains(response, "No workers replied")
        self.assertNotContains(response, "secret")


class RunHistory(TestCase):
    def test_success_and_failure_without_exception_message(self):
        def check_running():
            self.assertEqual(TaskRun.objects.get().state, "running")

        with (
            patch("core.tasks.maintain_archive", side_effect=check_running),
            patch("core.monitoring.sentry_sdk.metrics.count") as metric,
        ):
            result = maintain_partitions.apply()
        metric.assert_called_once_with(
            "curbwatch.tasks.completed",
            1,
            attributes={"task": "core.tasks.maintain_partitions", "outcome": "success"},
        )
        run = TaskRun.objects.get(task_id=result.id)
        self.assertEqual(run.state, "success")
        self.assertIsNotNone(run.finished_at)
        with patch("core.tasks.maintain_archive", side_effect=ValueError("private response")):
            result = maintain_partitions.apply(throw=False)
        run = TaskRun.objects.get(task_id=result.id)
        self.assertEqual(run.state, "failed")
        self.assertEqual(run.error_type, "ValueError")
        self.assertNotIn("private response", str(vars(run)))

    @override_settings(SYNC_PUBLIC=True)
    def test_backoff_and_skipped_claims(self):
        publish(CODE, prepare(CODE, fixture()))
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim)
        with (
            patch("core.tasks.nightly_window", return_value=True),
            patch("core.tasks.synchronize", side_effect=RuntimeError("private response")),
            self.assertLogs("core.tasks"),
        ):
            refresh.apply(args=("imports", CODE, claim))
        run = TaskRun.objects.get()
        self.assertEqual(run.state, "retry")
        self.assertEqual(run.error_type, "RuntimeError")
        self.assertNotIn(claim, str(vars(run)))
        refresh.apply(args=("imports", CODE, claim))
        self.assertEqual(TaskRun.objects.first().state, "skipped")

    def test_delivery_backoff_and_retention(self):
        user = User.objects.create_user(**PROFILE)
        Delivery.objects.create(user=user, event="signup")
        with patch("core.delivery.transmit", side_effect=OSError), self.assertLogs("core.delivery"):
            deliver.apply()
        self.assertEqual(TaskRun.objects.get().state, "retry")
        now = timezone.now()
        stale = TaskRun.objects.create(started_at=now - timedelta(hours=2))
        TaskRun.objects.create(started_at=now - timedelta(days=8))
        expire_runs(now)
        stale.refresh_from_db()
        self.assertEqual(stale.state, "interrupted")
        self.assertEqual(TaskRun.objects.count(), 2)
