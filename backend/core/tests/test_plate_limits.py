from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from threading import Barrier
from unittest.mock import patch

from django.contrib.auth.models import Permission
from django.core.cache import cache
from django.db import connections
from django.test import TransactionTestCase, override_settings
from django.urls import reverse
from django.utils import timezone
from rest_framework.test import APIClient, APITestCase

from core import plate_limits
from core.models import GarageCar, PlateActivity, PlateReview, User, Vehicle
from core.providers import new_york_city, washington_dc
from core.snapshots import prepare, publish
from core.tasks import dispatch

from .test_api import API, CACHE, CODE, PROFILE, fixture
from .test_garage import DATA, URL

Kind = PlateActivity.Kind
Reason = PlateReview.Reason
CHECKS = dict(
    CACHES=CACHE,
    SYNC_PUBLIC=False,
    ENABLE_CHECKS=True,
    ENABLE_NYC_CHECKS=True,
    ENABLE_DC_CHECKS=True,
)


@override_settings(**CHECKS)
class PlateLimits(APITestCase):
    @classmethod
    def setUpTestData(cls):
        cls.user = User.objects.create_user(**PROFILE)
        for code, name in [
            (CODE, "Syracuse, NY"),
            (washington_dc.CODE, "Washington, DC"),
            (new_york_city.CODE, "New York City, NY"),
        ]:
            publish(code, prepare(code, dict(fixture(), city=name)))

    def setUp(self):
        cache.clear()
        self.client.force_authenticate(self.user)

    def single(self, plate, state="NY", web=False):
        return self.client.post(
            API + ("web/" if web else "") + "vehicles/",
            dict(plate=plate, state=state, city=CODE, confirmed=True),
            format="json",
        )

    def stop(self, item, web=False):
        url = API + ("web/" if web else "") + "vehicles/" + str(item.pk) + "/"
        self.assertEqual(self.client.delete(url).status_code, 204)

    def test_account_required_for_lookups_and_saves(self):
        for prefix in ("", "web/"):
            for path in ("lookup/", "vehicles/", "vehicles/garage/"):
                response = APIClient().post(API + prefix + path, DATA, format="json")
                self.assertIn(response.status_code, (401, 403))
        self.assertFalse(PlateActivity.objects.exists())

    def test_garage_capacity_independent_of_monitoring_and_shared_across_clients(self):
        self.assertEqual(self.client.post(URL, DATA, format="json").status_code, 200)
        for i in range(4):
            GarageCar.objects.create(user=self.user, plate=f"CAR{i}", state="NY")
        self.assertEqual(self.client.post(URL, DATA, format="json").status_code, 200)
        for prefix in ("", "web/"):
            response = self.client.post(
                API + prefix + "vehicles/garage/", dict(DATA, plate="OTHER"), format="json"
            )
            self.assertEqual(response.status_code, 409)
            self.assertEqual(response.json()["code"], "garage_capacity")
        self.assertEqual(PlateActivity.objects.count(), 1)
        self.assertEqual(GarageCar.objects.count(), 5)
        self.assertFalse(Vehicle.objects.filter(plate="OTHER").exists())
        GarageCar.objects.get(plate="CAR1").delete()
        self.assertEqual(
            self.client.post(URL, dict(DATA, plate="OTHER"), format="json").status_code, 200
        )

    def test_multi_city_retries_and_partial_stops_count_once(self):
        self.assertEqual(self.client.post(URL, DATA, format="json").status_code, 200)
        self.assertEqual(self.client.post(URL, DATA, format="json").status_code, 200)
        self.assertEqual(self.single("00 TEST").status_code, 400)
        self.assertEqual(Vehicle.objects.count(), 3)
        self.stop(Vehicle.objects.get(city_id=CODE), web=True)
        self.assertEqual(self.single("00test").status_code, 201)
        self.assertEqual(PlateActivity.objects.get().kind, Kind.ADD)
        for vehicle in Vehicle.objects.all():
            self.stop(vehicle)
        self.assertEqual(PlateActivity.objects.filter(kind=Kind.STOP).count(), 1)
        self.assertFalse(PlateReview.objects.exists())

    def test_invalid_or_rolled_back_save_never_costs_a_slot(self):
        self.assertEqual(
            self.client.post(URL, dict(DATA, license_type="ZZZ"), format="json").status_code, 400
        )
        self.assertEqual(self.single("!").status_code, 400)
        self.assertFalse(Vehicle.objects.exists())
        self.assertFalse(PlateActivity.objects.exists())

    def test_capacity_includes_preexisting_rows_and_preserves_existing_access(self):
        for state in ["NY", "NJ", "PA", "CT", "MA"]:
            Vehicle.objects.create(user=self.user, city_id=CODE, state=state, plate="00TEST")
        self.assertEqual(self.client.post(URL, DATA, format="json").status_code, 200)
        self.assertEqual(Vehicle.objects.count(), 7)
        for response in [
            self.single("01TEST", web=True),
            self.client.post(URL, dict(DATA, plate="01TEST"), format="json"),
        ]:
            self.assertEqual(response.status_code, 409)
            self.assertEqual(response.json()["code"], "plate_capacity")
        self.assertFalse(PlateActivity.objects.exists())
        self.stop(Vehicle.objects.get(state="NJ"))
        self.assertEqual(self.single("01TEST").status_code, 201)
        self.assertFalse(PlateReview.objects.exists())

    def test_removing_and_readding_hits_the_hourly_limit_and_flags_churn(self):
        for i in range(3):
            self.assertEqual(self.single("TEST1", web=i == 1).status_code, 201)
            self.stop(Vehicle.objects.get(), web=i == 2)
        flag = PlateReview.objects.get()
        self.assertEqual(flag.reason, Reason.CHURN)
        self.assertEqual((flag.additions, flag.stops, flag.distinct_added), (3, 3, 1))
        self.assertTrue(User.objects.get().is_active)
        cache.clear()  # Simulate a different API process with cold rate-limit counters.
        denied = self.client.post(URL, DATA, format="json")
        self.assertEqual(denied.status_code, 429)
        self.assertEqual(denied.json()["code"], "plate_add_limit")
        self.assertTrue(3500 < int(denied["Retry-After"]) <= 3600)
        self.assertFalse(Vehicle.objects.exists())
        self.assertEqual(PlateActivity.objects.filter(kind=Kind.ADD).count(), 3)
        PlateActivity.objects.update(occurred_at=timezone.now() - timedelta(hours=1))
        self.assertEqual(self.single("TEST2").status_code, 201)

    def test_rolling_day_across_clients_and_users(self):
        for i in range(3):
            self.assertEqual(self.single(f"TEST{i}").status_code, 201)
        PlateActivity.objects.update(occurred_at=timezone.now() - timedelta(hours=2))
        self.assertEqual(self.single("TEST3", web=True).status_code, 201)
        self.assertFalse(PlateReview.objects.exists())
        self.assertEqual(self.client.post(URL, DATA, format="json").status_code, 200)
        flag = PlateReview.objects.get()
        self.assertEqual((flag.reason, flag.distinct_added), (Reason.ADDITIONS, 5))
        self.stop(Vehicle.objects.get(plate="TEST0"))
        denied = self.single("TEST5", web=True)
        self.assertEqual(denied.status_code, 429)
        self.assertTrue(21 * 3600 < int(denied["Retry-After"]) <= 22 * 3600)
        other = User.objects.create_user(**dict(PROFILE, email="second@example.invalid"))
        self.client.force_authenticate(other)
        self.assertEqual(self.single("TEST1").status_code, 201)
        self.assertNotEqual(
            PlateActivity.objects.get(user=other).digest,
            PlateActivity.objects.filter(user=self.user, kind=Kind.ADD).order_by("id")[1].digest,
        )
        self.client.force_authenticate(self.user)
        PlateActivity.objects.filter(user=self.user).update(
            occurred_at=timezone.now() - timedelta(days=1)
        )
        self.assertEqual(self.single("TEST5").status_code, 201)

    @patch("core.private.syracuse_portal.check", return_value=[])
    def test_unmonitored_distinct_searches_only_and_retention(self, check):
        def lookup(plate, web=False):
            return self.client.post(
                API + ("web/" if web else "") + "lookup/",
                {"plate": plate, "confirmed": True},
                format="json",
            )

        self.assertEqual(self.single("SAVED").status_code, 201)
        self.assertEqual(lookup("SAVED").status_code, 200)
        for i in range(7):
            self.assertEqual(lookup(f"TRY{i}", web=i % 2).status_code, 200)
        self.assertEqual(lookup("try1").status_code, 429)
        cache.clear()
        self.assertEqual(lookup("try1").status_code, 200)
        self.assertFalse(PlateReview.objects.exists())
        self.assertEqual(lookup("TRY7").status_code, 200)
        self.assertEqual(check.call_count, 10)
        self.assertEqual(PlateActivity.objects.filter(kind=Kind.LOOKUP).count(), 8)
        flag = PlateReview.objects.get()
        self.assertEqual((flag.reason, flag.distinct_checked), (Reason.LOOKUPS, 8))
        self.assertNotIn("TRY", str(flag.__dict__))
        self.assertTrue(all(len(row.digest) == 64 for row in PlateActivity.objects.all()))
        old = timezone.now() - timedelta(days=1)
        PlateActivity.objects.update(occurred_at=old)
        with self.settings(ENABLE_CHECKS=False):
            dispatch()
        self.assertFalse(PlateActivity.objects.exists())
        self.assertTrue(PlateReview.objects.exists())
        plate_limits.expire(timezone.now() + timedelta(days=30))
        self.assertFalse(PlateReview.objects.exists())

    def test_reviews_are_private_and_require_permission_to_acknowledge(self):
        flag = PlateReview.objects.create(
            user=self.user,
            reason=Reason.CHURN,
            flagged_at=timezone.now(),
            additions=3,
            stops=3,
            distinct_added=2,
            distinct_checked=0,
        )
        url = reverse("admin:core_platereview_changelist")
        staff = User.objects.create_user(
            **dict(PROFILE, email="staff@example.invalid"), is_staff=True
        )
        self.client.force_login(staff)
        self.assertEqual(self.client.get(url).status_code, 403)
        staff.user_permissions.add(Permission.objects.get(codename="view_platereview"))
        self.assertNotContains(self.client.get(url), "mark_reviewed")
        staff.user_permissions.add(Permission.objects.get(codename="change_platereview"))
        self.assertContains(self.client.get(url), "mark_reviewed")
        self.client.post(url, {"action": "mark_reviewed", "_selected_action": str(flag.pk)})
        flag.refresh_from_db()
        self.assertIsNotNone(flag.reviewed_at)
        self.assertTrue(User.objects.get(pk=self.user.pk).is_active)


@override_settings(**CHECKS)
class ConcurrentPlateLimits(TransactionTestCase):
    available_apps = ["core"]

    def test_concurrent_enrollments_cannot_both_claim_last_slot(self):
        cache.clear()
        publish(CODE, prepare(CODE, fixture()))
        owner = User.objects.create_user(**PROFILE)
        for i in range(4):
            Vehicle.objects.create(user=owner, city_id=CODE, plate=f"TEST{i}", state="NY")
        barrier = Barrier(2)

        def add(plate):
            try:
                client = APIClient()
                client.force_authenticate(owner)
                barrier.wait(timeout=10)
                return client.post(URL, dict(DATA, plate=plate), format="json").status_code
            finally:
                connections.close_all()

        with ThreadPoolExecutor(max_workers=2) as pool:
            self.assertEqual(sorted(pool.map(add, ["ONE", "TWO"])), [200, 409])
        self.assertEqual(Vehicle.objects.count(), 5)
        self.assertEqual(PlateActivity.objects.count(), 1)
