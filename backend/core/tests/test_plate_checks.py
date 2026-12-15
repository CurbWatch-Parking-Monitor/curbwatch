import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from threading import Event
from unittest.mock import Mock, patch

from django.core.cache import cache
from django.db import connections
from django.test import TestCase, TransactionTestCase, override_settings
from django.utils import timezone
from rest_framework.test import APIClient

from core.models import Notification, Ticket, User, Vehicle
from core.plate_checks import PlateLookup
from core.providers import new_york_city as nyc
from core.providers import washington_dc as dc
from core.snapshots import prepare, publish
from core.tasks import dispatch, refresh

from .test_api import API, CACHE, CODE, PROFILE, fixture

CHECKS = dict(
    CACHES=CACHE,
    SYNC_PUBLIC=False,
    ENABLE_CHECKS=True,
    ENABLE_DC_CHECKS=True,
    ENABLE_NYC_CHECKS=True,
)
ROW = {"ticket_number": "123", "status": "Open", "balance_cents": 1000}


def queued():
    with patch("core.tasks.refresh.apply_async") as send:
        dispatch()
    return [call.kwargs["args"] for call in send.call_args_list]


@override_settings(**CHECKS)
class SharedChecks(TestCase):
    @classmethod
    def setUpTestData(cls):
        for code, name in [
            (CODE, "Syracuse, NY"),
            (dc.CODE, "Washington, DC"),
            (nyc.CODE, "New York City, NY"),
        ]:
            publish(code, prepare(code, dict(fixture(), city=name)))
        cls.user = User.objects.create_user(**PROFILE)
        cls.other = User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))

    def setUp(self):
        cache.clear()
        self.enterContext(patch("core.tasks.time.sleep"))
        self.checkers = {code: Mock(return_value=[ROW]) for code in (CODE, dc.CODE, nyc.CODE)}
        self.enterContext(patch.dict("core.tasks.CHECKERS", self.checkers))
        self.release = timezone.now() - timedelta(days=1)
        self.enterContext(patch("core.tasks.nyc_finance.release_time", return_value=self.release))

    def vehicle(self, owner, city=CODE, state="NY", plate="SAME123", **kwargs):
        return Vehicle.objects.create(user=owner, city_id=city, state=state, plate=plate, **kwargs)

    def test_provider_specific_matches(self):
        for user in (self.user, self.other):
            self.vehicle(user)
            self.vehicle(user, dc.CODE)
            self.vehicle(user, nyc.CODE, license_type="PAS")
        self.vehicle(self.other, state="NJ")
        self.vehicle(self.other, dc.CODE, state="NJ")
        self.vehicle(self.other, nyc.CODE, state="NJ", license_type="PAS")
        self.vehicle(self.other, nyc.CODE, license_type="COM")
        self.vehicle(self.other, plate="OTHER123")
        jobs = queued()
        self.assertEqual(len(jobs), 7)
        self.assertNotIn("SAME123", str(jobs))
        self.assertEqual(queued(), [])
        for args in jobs:
            refresh(*args)
            refresh(*args)
        self.assertEqual(self.checkers[CODE].call_count, 2)
        self.assertEqual(self.checkers[dc.CODE].call_count, 2)
        self.assertEqual(self.checkers[nyc.CODE].call_count, 3)
        self.assertEqual(Ticket.objects.count(), 11)
        self.assertFalse(Vehicle.objects.filter(lease__isnull=False).exists())

    def test_preserves_private_history_and_preferences(self):
        old = timezone.now() - timedelta(hours=2)
        a = self.vehicle(self.user, last_success=old)
        b = self.vehicle(self.other, last_success=old, notifications_enabled=False)
        Ticket.objects.create(vehicle=a, number="123", details=dict(ROW, status="Closed"))
        Ticket.objects.create(vehicle=b, number="PRIVATE", details={})
        future = self.vehicle(
            self.other, state="NJ", next_check=timezone.now() + timedelta(minutes=30)
        )
        inactive = User.objects.create_user(
            **dict(PROFILE, email="inactive@example.invalid"), is_active=False
        )
        disabled = self.vehicle(inactive)
        with patch("core.tasks.queue_event") as send:
            (job,) = queued()
            refresh(*job)
        self.checkers[CODE].assert_called_once()
        self.assertEqual(Ticket.objects.filter(vehicle=a).count(), 1)
        self.assertEqual(Ticket.objects.filter(vehicle=b).count(), 2)
        self.assertEqual(Notification.objects.get().ticket.vehicle_id, a.pk)
        send.assert_called_once()
        self.assertEqual(send.call_args.args, (self.user, "ticket_status"))
        for car in [a, b]:
            car.refresh_from_db()
            self.assertIsNone(car.lease)
            self.assertGreater(car.last_success, old)
        self.assertEqual(a.last_success, b.last_success)
        self.assertEqual(a.next_check, b.next_check)
        self.assertFalse(Ticket.objects.filter(vehicle__in=[disabled, future]).exists())

    def test_group_spans_batches_and_survives_representative_removal(self):
        for state in "AL AR AZ CA CO CT DE FL GA HI ID IL IN IA KS KY LA MA MD ME MI MN".split():
            self.vehicle(self.user, state=state)
        (job,) = queued()
        self.assertEqual(Vehicle.objects.filter(lease=job[2]).count(), 22)
        Vehicle.objects.get(pk=job[1]).delete()
        refresh(*job)
        self.checkers[CODE].assert_called_once()
        self.assertEqual(Ticket.objects.count(), 21)

    def test_changed_claims_cannot_receive_an_older_response(self):
        a = self.vehicle(self.user)
        b = self.vehicle(self.other)
        replacement = uuid.uuid4()

        def replace(*args, **kwargs):
            Vehicle.objects.filter(pk=b.pk).update(lease=replacement)
            return [ROW]

        self.checkers[CODE].side_effect = replace
        (job,) = queued()
        refresh(*job)
        refresh(*job)
        self.checkers[CODE].assert_called_once()
        self.assertEqual(Ticket.objects.get().vehicle, a)
        b.refresh_from_db()
        self.assertEqual(b.lease, replacement)
        self.assertIsNone(b.last_success)

    def test_failures_back_off_independently(self):
        a = self.vehicle(self.user)
        b = self.vehicle(self.other, failures=2)
        self.checkers[CODE].side_effect = RuntimeError("unavailable")
        (job,) = queued()
        start = timezone.now()
        refresh(*job)
        self.checkers[CODE].assert_called_once()
        for car, failures, wait in [(a, 1, 2), (b, 3, 8)]:
            car.refresh_from_db()
            self.assertIsNone(car.lease)
            self.assertIsNone(car.last_success)
            self.assertEqual(car.failures, failures)
            self.assertGreaterEqual(car.next_check, start + timedelta(minutes=wait))
        self.assertEqual(queued(), [])

    def test_nyc_preserves_individual_release_state(self):
        old = timezone.now() - timedelta(hours=8)
        current = self.vehicle(
            self.user,
            nyc.CODE,
            license_type="PAS",
            last_success=old,
            source_updated_at=self.release,
        )
        new = self.vehicle(self.other, nyc.CODE, license_type="PAS")
        (job,) = queued()
        refresh(*job)
        current.refresh_from_db()
        new.refresh_from_db()
        self.assertEqual(current.last_success, old)
        self.assertEqual(new.source_updated_at, self.release)
        self.assertEqual(Ticket.objects.get().vehicle, new)
        # A provider rollback must never replace a newer successful snapshot.
        Vehicle.objects.update(
            next_check=timezone.now(), source_updated_at=self.release + timedelta(hours=1)
        )
        (job,) = queued()
        refresh(*job)
        self.checkers[nyc.CODE].assert_called_once()
        self.assertEqual(Vehicle.objects.filter(failures=1).count(), 2)


@override_settings(**CHECKS)
class ConcurrentChecks(TransactionTestCase):
    # Include the partitioned archive's SQL-only foreign keys in Django's cascading flush.
    available_apps = ["core"]

    def test_two_workers_and_overlapping_claims(self):
        publish(CODE, prepare(CODE, fixture()))
        owner = User.objects.create_user(**PROFILE)
        cars = [
            Vehicle.objects.create(
                user=owner,
                city_id=CODE,
                plate="TEST482",
                state=state,
                lease=uuid.uuid4(),
                next_check=timezone.now() + timedelta(minutes=35),
            )
            for state in ("NY", "NJ")
        ]
        entered, release = Event(), Event()

        def lookup(*args, **kwargs):
            entered.set()
            if not release.wait(10):
                raise RuntimeError("test timed out")
            return [ROW]

        def worker(car):
            try:
                refresh.run("checks", str(car.pk), str(car.lease))
            finally:
                connections.close_all()

        checker = Mock(side_effect=lookup)
        with (
            patch.dict("core.tasks.CHECKERS", {CODE: checker}),
            patch("core.tasks.time.sleep"),
            ThreadPoolExecutor(max_workers=2) as pool,
        ):
            first = pool.submit(worker, cars[0])
            try:
                self.assertTrue(entered.wait(10))
                with PlateLookup.for_vehicle(cars[1]).lock(wait=False) as acquired:
                    self.assertFalse(acquired)
                client = APIClient()
                client.force_authenticate(owner)
                with patch("core.private.syracuse_portal.check") as transient:
                    response = client.post(
                        API + "web/lookup/",
                        {"plate": cars[0].plate, "confirmed": True},
                        format="json",
                    )
                    self.assertEqual(response.status_code, 429)
                    transient.assert_not_called()
                second = pool.submit(worker, cars[1])
            finally:
                release.set()
            first.result(timeout=10)
            second.result(timeout=10)
        checker.assert_called_once()
        self.assertEqual(Ticket.objects.count(), 2)
        self.assertFalse(Vehicle.objects.filter(lease__isnull=False).exists())
