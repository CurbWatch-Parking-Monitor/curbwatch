from datetime import timedelta
from importlib import import_module
from unittest.mock import Mock, patch

from django.apps import apps
from django.core.cache import cache
from django.core.management import call_command
from django.db import connection
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.models import Delivery, GarageCar, PlateActivity, Ticket, User, Vehicle
from core.providers import CHECKERS, buffalo, montgomery, new_york_city, washington_dc
from core.providers.ticket_agencies import BALTIMORE
from core.snapshots import prepare, publish
from core.tasks import refresh

from .test_api import API, CACHE, CODE, PROFILE, fixture
from .test_garage import DATA, URL
from .test_plate_checks import ROW, queued


def install(code, name):
    publish(code, prepare(code, dict(fixture(), city=name)))


@override_settings(
    CACHES=CACHE,
    SYNC_PUBLIC=False,
    ENABLE_CHECKS=True,
    ENABLE_DC_CHECKS=True,
    ENABLE_NYC_CHECKS=True,
    ENABLE_MONTGOMERY_CHECKS=True,
)
class MonitoringCoverage(APITestCase):
    @classmethod
    def setUpTestData(cls):
        cls.user = User.objects.create_user(**PROFILE)
        cls.other = User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))
        install(CODE, "Syracuse, NY")

    def setUp(self):
        cache.clear()
        self.client.force_authenticate(self.user)

    def save(self, **changes):
        response = self.client.post(URL, DATA | changes, format="json")
        self.assertEqual(response.status_code, 200, response.content)
        return response.json()

    def single(self, code, plate="00TEST", **changes):
        data = dict(city=code, plate=plate, state="NY", confirmed=True) | changes
        result = self.client.post(API + "vehicles/", data, format="json")
        self.assertEqual(result.status_code, 201, result.content)

    def stop(self, vehicle):
        response = self.client.delete(f"{API}vehicles/{vehicle.pk}/")
        self.assertEqual(response.status_code, 204)

    def test_upgrade_picks_up_unused_locations_without_restarting_existing_ones(self):
        install(washington_dc.CODE, "Washington, DC")
        install(buffalo.CODE, "Buffalo, NY")
        install(montgomery.CODE, "Montgomery County, MD")
        for owner, code in [(self.user, CODE), (self.other, washington_dc.CODE)]:
            Vehicle.objects.create(
                user=owner,
                city_id=code,
                plate="TEST",
                state="NY",
                next_check=timezone.now() + timedelta(hours=1),
            )
        migration = import_module("core.migrations.0024_monitoring_coverage")
        with connection.schema_editor(atomic=False) as editor:
            migration.prior_coverage(apps, editor)
        self.assertEqual(len(queued()), 2)
        for owner, code in [(self.user, CODE), (self.other, washington_dc.CODE)]:
            self.assertEqual(
                set(owner.vehicle_set.values_list("city_id", flat=True)),
                {code, buffalo.CODE, montgomery.CODE},
            )

    def test_upgrade_uses_saved_nyc_type_only_for_matching_monitored_registration(self):
        self.save(license_type="MOT")
        self.single(CODE, "SINGLE")
        GarageCar.objects.create(user=self.user, plate="GARAGE", state="NY", license_type="PAS")
        GarageCar.objects.create(user=self.user, plate="SINGLE", state="PA", license_type="COM")
        Vehicle.objects.update(pending_nyc_type="")
        migration = import_module("core.migrations.0024_monitoring_coverage")
        with connection.schema_editor(atomic=False) as editor:
            migration.prior_coverage(apps, editor)
        install(new_york_city.CODE, "New York City, NY")
        queued()
        monitor = Vehicle.objects.get(city_id=new_york_city.CODE)
        self.assertEqual((monitor.plate, monitor.license_type), ("00TEST", "MOT"))
        self.assertFalse(Vehicle.objects.filter(plate="GARAGE").exists())

    @override_settings(ENABLE_BALTIMORE_CHECKS=True, PASSPORT_ENABLED_CITIES={"us-md-frederick"})
    def test_individual_agency_consent_is_separate_from_automatic_expansion(self):
        self.save()
        call_command("install_ticket_agencies", verbosity=0)
        self.single(BALTIMORE, "AGENCY")
        install(buffalo.CODE, "Buffalo, NY")
        queued()
        self.assertEqual(
            set(Vehicle.objects.values_list("plate", "city_id")),
            {("00TEST", CODE), ("00TEST", buffalo.CODE), ("AGENCY", BALTIMORE)},
        )
        self.assertEqual({row["city"] for row in self.save(plate="NEW")}, {CODE, buffalo.CODE})

    def test_manual_enrollment_before_dispatch_preserves_pending_locations_and_stops(self):
        self.save()
        install(washington_dc.CODE, "Washington, DC")
        install(buffalo.CODE, "Buffalo, NY")
        self.single(washington_dc.CODE, "00TEST")
        self.stop(Vehicle.objects.get(city_id=washington_dc.CODE))
        queued()
        self.assertEqual(
            set(Vehicle.objects.values_list("city_id", flat=True)), {CODE, buffalo.CODE}
        )

    def test_new_locations_preserve_existing_history_limits_and_preferences(self):
        install(new_york_city.CODE, "New York City, NY")
        install(washington_dc.CODE, "Washington, DC")
        self.save(notifications_enabled=False)
        self.single(new_york_city.CODE, license_type="PAS")
        self.client.force_authenticate(self.other)
        self.save()
        original = Vehicle.objects.filter(user=self.user).earliest("confirmed_at")
        ticket = Ticket.objects.create(vehicle=original, number="OLD", details={})
        later = timezone.now() + timedelta(hours=3)
        Vehicle.objects.update(next_check=later, last_success=timezone.now(), failures=2)
        previous = list(Vehicle.objects.values())
        install(buffalo.CODE, "Buffalo, NY")
        install(montgomery.CODE, "Montgomery County, MD")
        jobs = queued()
        # Both owners share a provider lookup, but each gets their own subscriptions.
        self.assertEqual(len(jobs), 2)
        self.assertEqual(queued(), [])
        for row in previous:
            row.pop("considered_cities")
            self.assertTrue(Vehicle.objects.filter(**row).exists())
        self.assertEqual(Ticket.objects.get().pk, ticket.pk)
        self.assertEqual(PlateActivity.objects.count(), 2)
        new = Vehicle.objects.filter(city_id__in=[buffalo.CODE, montgomery.CODE])
        self.assertEqual(new.count(), 4)
        for monitor in new:
            self.assertEqual(monitor.notifications_enabled, monitor.user_id == self.other.pk)
            self.assertEqual(monitor.license_type, "")
            self.assertIsNone(monitor.last_success)
            self.assertEqual(monitor.failures, 0)
            if monitor.user_id == self.user.pk:
                self.assertEqual(monitor.confirmed_at, original.confirmed_at)
        checker = Mock(return_value=[ROW])
        with (
            patch.dict(CHECKERS, {buffalo.CODE: checker, montgomery.CODE: checker}),
            patch("core.tasks.time.sleep"),
        ):
            for job in jobs:
                refresh(*job)
        self.assertEqual(checker.call_count, 2)
        self.assertEqual(Ticket.objects.filter(vehicle__in=new).count(), 4)
        self.assertFalse(Delivery.objects.exists())

    def test_new_checker_for_installed_map_and_stopped_subscriptions(self):
        code = "us-ny-example"
        install(code, "Example, NY")
        self.save()
        Vehicle.objects.update(next_check=timezone.now() + timedelta(days=1))
        self.assertEqual(queued(), [])
        with patch.dict(CHECKERS, {code: Mock()}):
            self.assertEqual(len(queued()), 1)
            added = Vehicle.objects.get(city_id=code)
            self.stop(added)
            install(code, "Example, NY")
            install(buffalo.CODE, "Buffalo, NY")
            self.assertEqual(len(queued()), 1)
            self.assertEqual(
                set(Vehicle.objects.values_list("city_id", flat=True)), {CODE, buffalo.CODE}
            )
            self.assertEqual(
                {v["city"] for v in self.save(plate="NEW")}, {CODE, code, buffalo.CODE}
            )

    def test_only_eligible_active_registrations_are_extended(self):
        self.save(state="PR")
        self.single(CODE)
        self.save(plate="GONE")
        self.stop(Vehicle.objects.get(plate="GONE"))
        Vehicle.objects.create(user=self.user, city_id=CODE, plate="UNKNOWN", state="MD")
        Vehicle.objects.create(user=self.other, city_id=CODE, plate="INACTIVE", state="NY")
        User.objects.filter(pk=self.other.pk).update(is_active=False)
        Vehicle.objects.update(next_check=timezone.now() + timedelta(days=1))
        install(montgomery.CODE, "Montgomery County, MD")
        with self.settings(ENABLE_CHECKS=False):
            self.assertEqual(queued(), [])
        with self.settings(ENABLE_MONTGOMERY_CHECKS=False):
            self.assertEqual(queued(), [])
        self.assertFalse(Vehicle.objects.filter(city_id=montgomery.CODE).exists())
        self.assertEqual(len(queued()), 1)
        car = Vehicle.objects.get(city_id=montgomery.CODE)
        self.assertEqual((car.user_id, car.plate, car.state), (self.user.pk, "00TEST", "NY"))
        User.objects.filter(pk=self.other.pk).update(is_active=True)
        self.assertEqual(len(queued()), 1)
        self.assertEqual(
            Vehicle.objects.get(user=self.other, city_id=montgomery.CODE).plate, "INACTIVE"
        )

    def test_nyc_uses_explicit_garage_type_only_and_existing_cities_stay_scoped(self):
        install(washington_dc.CODE, "Washington, DC")
        self.save(license_type="com")
        self.single(CODE, "SINGLE")
        Vehicle.objects.update(next_check=timezone.now() + timedelta(days=1))
        install(new_york_city.CODE, "New York City, NY")
        self.assertEqual(len(queued()), 1)
        nyc = Vehicle.objects.get(city_id=new_york_city.CODE)
        self.assertEqual((nyc.plate, nyc.license_type), ("00TEST", "COM"))
        self.assertFalse(Vehicle.objects.exclude(pending_nyc_type="").exists())
        self.assertEqual(Vehicle.objects.filter(plate="SINGLE").count(), 1)
        self.stop(nyc)
        install(buffalo.CODE, "Buffalo, NY")
        self.assertEqual(len(queued()), 2)
        self.assertFalse(Vehicle.objects.filter(city_id=new_york_city.CODE).exists())
        self.assertEqual(Vehicle.objects.filter(plate="SINGLE").count(), 2)
