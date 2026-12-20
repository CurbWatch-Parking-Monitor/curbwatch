import io
import json
import uuid
from datetime import timedelta
from unittest.mock import Mock, patch

from django.contrib.admin.models import LogEntry
from django.contrib.auth.models import Permission
from django.test import Client, TestCase, override_settings
from django.urls import reverse
from django.utils import formats, timezone

from core.archive import synchronize
from core.import_errors import ImportValidationError
from core.models import Block, City, Notification, PublicViolation, TaskRun, Ticket, User, Vehicle
from core.providers import CHECKERS, IMPORTERS, STREET_MAPS, dc_source, denver, syracuse
from core.providers import new_york_city as nyc
from core.providers import washington_dc as dc
from core.providers.ticket_agencies import PASSPORT
from core.public_imports import dc_download
from core.snapshots import prepare, publish
from core.tasks import refresh

from .test_api import CACHE, CODE, PROFILE, fixture
from .test_archive import feature, mock_feed
from .test_dc import MONTH, streets
from .test_maryland import install_agencies
from .test_plate_checks import ROW, queued


def city_run(action, code=CODE):
    return reverse("admin:core_city_run", args=[code, action])


def all_cities_run(action):
    return reverse("admin:core_city_run_all", args=[action])


@override_settings(CACHES=CACHE)
class AdminRuns(TestCase):
    @classmethod
    def setUpTestData(cls):
        publish(CODE, prepare(CODE, fixture()))
        publish(nyc.CODE, prepare(nyc.CODE, dict(fixture(), city="New York City, NY")))
        cls.later = timezone.now() + timedelta(hours=5)
        City.objects.update(next_check=cls.later)
        cls.admin = User.objects.create_superuser(**PROFILE)
        cls.owner = User.objects.create_user(**dict(PROFILE, email="driver@example.invalid"))
        cls.car = Vehicle.objects.create(
            user=cls.owner, city_id=CODE, state="NY", plate="DEMO123", next_check=cls.later
        )
        cls.single = reverse("admin:core_vehicle_run", args=[cls.car.pk, "plates"])
        cls.confirm = {"enrollment": cls.car.confirmed_at.isoformat()}

    def setUp(self):
        self.client.force_login(self.admin)
        self.enterContext(patch("core.tasks.time.sleep"))
        self.enterContext(patch("core.tasks.nightly_window", return_value=False))

    def test_all_city_controls_require_permissions_and_confirmation(self):
        listing = reverse("admin:core_city_changelist")
        client = Client(enforce_csrf_checks=True)
        client.force_login(self.admin)
        self.owner.is_staff = True
        self.owner.save()
        self.owner.user_permissions.add(Permission.objects.get(codename="change_city"))
        self.client.force_login(self.owner)
        page = client.get(listing)
        popup = client.get(listing, {"_popup": 1})
        vehicles = client.get(reverse("admin:core_vehicle_changelist"))
        limited = self.client.get(listing)
        for action in ["recompute", "full", "plates"]:
            url = all_cities_run(action)
            self.assertContains(page, url, count=1)
            for response in (popup, vehicles, limited):
                self.assertNotContains(response, url)
            self.assertEqual(self.client.get(url).status_code, 403)
            self.assertEqual(self.client.post(url).status_code, 403)
            self.assertContains(client.get(url), 'name="csrfmiddlewaretoken"')
            self.assertEqual(client.post(url).status_code, 403)
        self.assertEqual(client.get(all_cities_run("unknown")).status_code, 403)
        self.owner.user_permissions.add(Permission.objects.get(codename="change_vehicle"))
        page = self.client.get(listing)
        self.assertContains(page, all_cities_run("plates"))
        self.assertNotContains(page, all_cities_run("full"))
        self.assertNotContains(page, all_cities_run("recompute"))
        self.assertFalse(LogEntry.objects.exists())
        self.assertFalse(City.objects.exclude(recompute_requested_at=None).exists())
        self.assertEqual(queued(), [])

    def test_recompute_all_cities_includes_local_maps_and_skips_empty_or_pending(self):
        install_agencies()
        publish("us-ny-example", prepare("us-ny-example", fixture()))
        url = all_cities_run("recompute")
        self.assertContains(self.client.get(url), "3 eligible cities")
        earlier = timezone.now() - timedelta(hours=1)
        City.objects.filter(pk=CODE).update(recompute_requested_at=earlier)
        self.assertContains(self.client.post(url, follow=True), "across 2 cities")
        self.assertContains(self.client.post(url, follow=True), "No new work")
        self.assertEqual(City.objects.get(pk=CODE).recompute_requested_at, earlier)
        self.assertEqual(City.objects.exclude(recompute_requested_at=None).count(), 3)
        self.assertCountEqual(
            LogEntry.objects.values_list("object_id", flat=True), [nyc.CODE, "us-ny-example"]
        )
        self.assertFalse(City.objects.exclude(admin_requested_at=None).exists())
        self.assertNotContains(self.client.get(url), 'class="default" type="submit"')

    def test_run_all_imports_includes_bundled_maps_and_preserves_worker_claims(self):
        street = next(iter(STREET_MAPS))
        publish(street, prepare(street, fixture() | {"city": "Boulder, CO"}))
        publish("us-ny-example", prepare("us-ny-example", fixture()))
        url = all_cities_run("full")
        self.assertContains(self.client.get(url), "3 eligible cities")
        claim = uuid.uuid4()
        City.objects.filter(pk=CODE).update(lease=claim)
        self.assertContains(self.client.post(url, follow=True), "across 2 cities")
        self.assertContains(self.client.post(url, follow=True), "No new work")
        self.assertCountEqual(
            LogEntry.objects.values_list("object_id", flat=True), [nyc.CODE, street]
        )
        self.assertCountEqual(
            City.objects.exclude(admin_requested_at=None).values_list("pk", flat=True),
            [nyc.CODE, street],
        )
        city = City.objects.get(pk=CODE)
        self.assertEqual((city.lease, city.next_check), (claim, self.later))
        self.assertFalse(City.objects.exclude(recompute_requested_at=None).exists())

    def test_check_all_cities_counts_active_eligible_monitors_and_logs_by_city(self):
        publish(dc.CODE, prepare(dc.CODE, fixture() | {"city": "Washington, DC"}))
        publish(denver.CODE, prepare(denver.CODE, fixture() | {"city": "Denver, CO"}))
        inactive = User.objects.create_user(
            **dict(PROFILE, email="off@example.invalid"), is_active=False
        )
        for user, code, plate in [
            (self.owner, dc.CODE, "SECOND"),
            (self.owner, dc.CODE, "THIRD"),
            (self.owner, denver.CODE, "UNSUPPORTED"),
            (inactive, CODE, "INACTIVE"),
            (self.owner, nyc.CODE, "BUSY"),
        ]:
            Vehicle.objects.create(
                user=user, city_id=code, state="NY", plate=plate, next_check=self.later
            )
        url = all_cities_run("plates")
        preview = self.client.get(url)
        self.assertContains(preview, "4 active monitors")
        self.assertContains(preview, "may incur charges")
        self.assertNotContains(preview, self.car.plate)
        Vehicle.objects.filter(plate="BUSY").update(lease=uuid.uuid4())
        self.assertContains(self.client.post(url, follow=True), "3 active monitors across 2 cities")
        self.assertContains(self.client.post(url, follow=True), "No new work")
        self.assertCountEqual(
            Vehicle.objects.exclude(admin_requested_at=None).values_list("plate", flat=True),
            [self.car.plate, "SECOND", "THIRD"],
        )
        self.assertCountEqual(LogEntry.objects.values_list("object_id", flat=True), [CODE, dc.CODE])
        self.assertFalse(City.objects.exclude(admin_requested_at=None).exists())

    def test_recompute_from_saved_blocks_only(self):
        from core import atlas, tasks

        code = "us-ny-example"
        publish(code, prepare(code, fixture()))
        url = city_run("recompute", code)
        self.assertContains(self.client.get(url), "2 street blocks")
        other = City.objects.get(pk=CODE)
        city = City.objects.get(pk=code)
        next_check = city.next_check
        previous = city.recomputed_at
        self.assertIsNotNone(previous)
        city.atlas["baseline"] = {"rows": 10}
        city.save(update_fields=["atlas"])
        Block.objects.filter(city=city).update(windows=b"")
        for _ in range(2):
            self.client.post(url)
        self.assertEqual(LogEntry.objects.count(), 1)
        self.assertContains(self.client.get(url), "already queued")
        with patch.object(tasks.recompute_map, "apply_async") as queue:
            tasks.dispatch()
            tasks.dispatch()
            queue.assert_called_once()
            self.assertEqual(queue.call_args.kwargs["queue"], "imports")
            args = queue.call_args.kwargs["args"]
        with patch.object(atlas, "calculate", wraps=atlas.calculate) as calc:
            tasks.recompute_map(*args)
            tasks.recompute_map(*args)
            self.assertEqual(calc.call_count, 2)
        revision = city.revision
        city.refresh_from_db()
        self.assertNotEqual(city.revision, revision)
        self.assertGreater(city.recomputed_at, previous)
        self.assertIsNone(city.recompute_requested_at)
        self.assertEqual(city.next_check, next_check)
        self.assertEqual(city.atlas["baseline"], {"rows": 10})
        self.assertEqual(len(Block.objects.get(city=city, number=100).windows), 4200)
        self.assertEqual(City.objects.get(pk=CODE).revision, other.revision)
        self.assertFalse(Vehicle.objects.exclude(admin_requested_at=None).exists())

    def test_recompute_rollback_and_missing_blocks(self):
        from core.tasks import recompute_map

        install_agencies()
        agency = City.objects.filter(coverage_end=None).first()
        self.assertContains(self.client.get(city_run("recompute", agency.pk)), "no street blocks")
        self.client.post(city_run("recompute", agency.pk))
        self.assertFalse(LogEntry.objects.exists())
        self.client.post(city_run("recompute"))
        city = City.objects.get(pk=CODE)
        Block.objects.filter(city=city).update(windows=b"")
        with (
            patch("core.atlas.save_file", side_effect=RuntimeError),
            self.assertRaises(RuntimeError),
        ):
            recompute_map(CODE, city.recompute_requested_at.isoformat())
        after = City.objects.get(pk=CODE)
        self.assertEqual((after.atlas, after.revision), (city.atlas, city.revision))
        self.assertEqual(after.recomputed_at, city.recomputed_at)
        self.assertIsNone(after.recompute_requested_at)
        self.assertFalse(Block.objects.filter(city=city).exclude(windows=b"").exists())

    def test_links_confirm_without_writes_and_require_csrf(self):
        for model, pk, actions in [
            ("city", CODE, [city_run("recompute"), city_run("full"), city_run("plates")]),
            ("vehicle", self.car.pk, [self.single]),
        ]:
            for page in [
                reverse(f"admin:core_{model}_changelist"),
                reverse(f"admin:core_{model}_change", args=[pk]),
            ]:
                response = self.client.get(page)
                for action in actions:
                    self.assertContains(response, action)
        client = Client(enforce_csrf_checks=True)
        client.force_login(self.admin)
        for action in [city_run("recompute"), city_run("full"), city_run("plates"), self.single]:
            self.assertContains(client.get(action), 'name="csrfmiddlewaretoken"')
            self.assertEqual(client.post(action, self.confirm).status_code, 403)
        self.assertFalse(LogEntry.objects.exists())
        self.assertEqual(queued(), [])

    def test_permissions_apply_to_direct_requests_as_well_as_links(self):
        self.owner.is_staff = True
        self.owner.save()
        self.owner.user_permissions.add(
            *Permission.objects.filter(codename__in=["view_city", "view_vehicle"])
        )
        self.client.force_login(self.owner)
        for action in [city_run("recompute"), city_run("full"), city_run("plates"), self.single]:
            self.assertEqual(self.client.get(action).status_code, 403)
            self.assertEqual(self.client.post(action, self.confirm).status_code, 403)
        self.owner.user_permissions.add(Permission.objects.get(codename="change_city"))
        listing = self.client.get(reverse("admin:core_city_changelist"))
        self.assertNotContains(listing, city_run("recompute"))
        self.assertNotContains(listing, city_run("full"))
        self.assertNotContains(listing, city_run("plates"))
        self.assertEqual(self.client.post(city_run("full")).status_code, 403)
        self.owner.user_permissions.add(Permission.objects.get(codename="change_vehicle"))
        self.assertContains(self.client.get(city_run("plates")), "1 eligible monitor")
        self.assertEqual(self.client.post(self.single, self.confirm).status_code, 302)
        self.assertEqual(LogEntry.objects.get().user, self.owner)

    def test_supported_city_actions_remain_visible_during_a_full_import(self):
        install_agencies()
        codes = CHECKERS.keys() | IMPORTERS.keys() | STREET_MAPS.keys()
        for code in codes - set(City.objects.values_list("pk", flat=True)):
            publish(
                code, prepare(code, fixture() | {"city": "Example, " + code.split("-")[1].upper()})
            )
        self.client.post(city_run("full"))
        listing = self.client.get(reverse("admin:core_city_changelist"))
        self.assertContains(listing, ">Recompute all blocks</a>", count=len(codes) - len(PASSPORT))
        self.assertContains(listing, ">Run full import</a>", count=len(codes) - len(PASSPORT))
        self.assertContains(listing, ">Check all plates</a>", count=len(codes))
        self.assertContains(listing, "Full import pending", count=1)
        recorded = City.objects.get(pk=CODE).recomputed_at
        self.assertContains(listing, formats.localize(timezone.localtime(recorded)))
        self.assertContains(listing, 'class="field-last_computation">—</td>')
        for code in codes:
            with self.subTest(code=code):
                detail = self.client.get(reverse("admin:core_city_change", args=[code]))
                for action in ["full", "plates", "recompute"]:
                    if code in PASSPORT and action != "plates":
                        self.assertNotContains(listing, city_run(action, code))
                        self.assertNotContains(detail, city_run(action, code))
                        self.assertEqual(self.client.post(city_run(action, code)).status_code, 403)
                        continue
                    self.assertContains(listing, city_run(action, code))
                    self.assertContains(detail, city_run(action, code))
        self.assertContains(self.client.get(city_run("full")), "already queued or running")
        self.assertEqual(LogEntry.objects.count(), 1)

    def test_baltimore_full_import_queues_without_a_seed_map(self):
        install_agencies()
        code = "us-md-baltimore-city"
        url = city_run("full", code)
        self.assertContains(self.client.get(url), "public ticket archive")
        self.assertEqual(self.client.post(url).status_code, 302)
        self.assertIsNotNone(City.objects.get(pk=code).admin_requested_at)

    def test_explain_missing_sources_without_stranding_work(self):
        install_agencies()
        publish("us-ny-example", prepare("us-ny-example", fixture()))
        publish(denver.CODE, prepare(denver.CODE, fixture() | {"city": "Denver, CO"}))
        self.assertContains(
            self.client.get(city_run("full", denver.CODE)), "citywide ticket totals"
        )
        for code, action, reason in [
            ("us-ny-example", "full", "no automatic import source"),
            (denver.CODE, "plates", "no recurring plate lookup provider"),
        ]:
            with self.subTest(code=code):
                url = city_run(action, code)
                response = self.client.get(url)
                self.assertContains(response, reason)
                self.assertNotContains(response, 'class="default" type="submit"')
                self.assertContains(self.client.post(url, follow=True), reason)
        self.assertEqual(self.client.post(city_run("unknown")).status_code, 403)
        self.assertFalse(LogEntry.objects.exists())
        self.assertFalse(City.objects.filter(admin_requested_at__isnull=False).exists())
        self.assertFalse(Vehicle.objects.filter(admin_requested_at__isnull=False).exists())

    def test_public_archive_explains_first_batch_and_shows_pending_city(self):
        url = reverse("admin:core_publicviolation_changelist")
        self.assertContains(self.client.get(url), "first public ticket batch")
        self.assertNotContains(self.client.get(url, {"q": "unknown"}), "first public ticket batch")
        self.client.post(city_run("full"))
        pending = self.client.get(url)
        self.assertContains(pending, "Imports pending")
        self.assertContains(pending, "Refresh results")
        self.assertEqual(list(pending.context["pending_imports"]), ["Syracuse, NY"])
        other = self.client.get(url, {"city__code__exact": nyc.CODE})
        self.assertNotContains(other, "Imports pending")
        self.assertNotContains(other, "first public ticket batch")

    def test_bundled_street_maps_reimport_only_on_request(self):
        for code in STREET_MAPS:
            data = fixture() | dict(
                version=4, weeks=0, categories=[], city="Example, CO", timeZone="America/Denver"
            )
            data["streets"][0]["blocks"].pop(0)
            publish(code, prepare(code, data))
            self.assertEqual(queued(), [])
            url = city_run("full", code)
            self.assertContains(self.client.get(url), "street map bundled")
            self.client.post(url)
            self.client.post(url)
            (job,) = queued()
            self.assertEqual(job[:2], ["imports", code])
            data["streets"][0]["name"] = "New St"
            with patch(
                "core.archive.gzip.open", return_value=io.BytesIO(json.dumps(data).encode())
            ) as source:
                refresh(*job)
                refresh(*job)
            self.assertEqual(source.call_count, 1)
            self.assertEqual(source.call_args.args[0].name, STREET_MAPS[code])
            self.assertEqual(Block.objects.get(city_id=code).street, "New St")
            city = City.objects.get(pk=code)
            self.assertIsNone(city.lease)
            self.assertIsNone(city.admin_requested_at)
            self.assertIsNotNone(city.last_success)
            self.assertEqual(queued(), [])
        self.assertFalse(PublicViolation.objects.exists())

    def test_full_rechecks_unchanged_release_through_batches_outside_window(self):
        with mock_feed():
            synchronize(CODE)
        # Existing incremental checkpoints must not skip a year in the new full run.
        city = City.objects.get(pk=CODE)
        city.archive_state.update(pending=True, historical_years={"2007": 1})
        city.save(update_fields=["archive_state"])
        self.client.post(city_run("full"))
        self.client.post(city_run("full"))
        self.assertEqual(LogEntry.objects.count(), 1)
        with (
            mock_feed(),
            patch.object(syracuse, "HISTORICAL_YEARS", [2007, 2008]),
            patch.object(
                syracuse, "fetch_year", side_effect=lambda y, v: [feature(y, f"{y}-02-01", "Paid")]
            ) as history,
        ):
            for _ in range(3):
                (job,) = queued()
                self.assertEqual(job[:2], ["imports", CODE])
                self.assertEqual(queued(), [])
                refresh.apply(args=job)
                refresh(*job)
            self.assertEqual([c.args[0] for c in history.call_args_list], [2007, 2008])
            syracuse.fetch_tickets.assert_called_once_with(None, 1, corrections=[])
        city.refresh_from_db()
        self.assertIsNone(city.admin_requested_at)
        self.assertIsNone(city.lease)
        self.assertGreater(city.next_check, timezone.now())
        self.assertEqual(queued(), [])
        self.assertIn("Completed full import", TaskRun.objects.first().summary)
        self.assertEqual(City.objects.get(pk=nyc.CODE).next_check, self.later)
        self.assertEqual(Vehicle.objects.get().next_check, self.later)

    def test_failure_reports_city_scope_safe_reason_and_clears_after_recovery(self):
        self.client.post(city_run("full"))
        (job,) = queued()
        with (
            mock_feed([feature(1, "2026-01-02", "Paid")] * 2),
            self.assertLogs("core.tasks") as logs,
        ):
            refresh.apply(args=job)
        city = City.objects.get(pk=CODE)
        run = TaskRun.objects.first()
        self.assertIn(CODE, run.summary)
        self.assertIn("Reconciling", run.summary)
        self.assertIn("retry in 2 min", run.summary)
        self.assertEqual(city.import_status, run.summary)
        self.assertNotIn("TEST-1", str(logs.output))
        listing = self.client.get(reverse("admin:core_city_changelist"))
        self.assertContains(listing, "Last computation")
        self.assertNotContains(listing, "Import status")
        self.assertNotContains(listing, run.summary)
        detail = self.client.get(reverse("admin:core_city_change", args=[CODE]))
        self.assertContains(detail, run.summary)
        City.objects.filter(pk=CODE).update(next_check=timezone.now())
        (job,) = queued()
        with mock_feed():
            refresh.apply(args=job)
        city.refresh_from_db()
        self.assertEqual(city.import_status, "")

    def test_safe_source_validation_details_are_visible(self):
        self.client.post(city_run("full"))
        (job,) = queued()
        with (
            patch(
                "core.tasks.synchronize",
                side_effect=ImportValidationError("Incomplete NYC issue day"),
            ),
            self.assertLogs("core.tasks"),
        ):
            refresh.apply(args=job)
        self.assertIn("Incomplete NYC issue day", TaskRun.objects.get().summary)

    def test_limit_queue_renew_claim_and_record_stage_before_interruption(self):
        publish(dc.CODE, prepare(dc.CODE, dict(fixture(), city="Washington, DC")))
        City.objects.update(next_check=timezone.now(), admin_requested_at=timezone.now())

        def imports():
            return [job for job in queued() if job[0] == "imports"]

        jobs = imports()
        self.assertEqual(len(jobs), 2)
        self.assertEqual(imports(), [])
        code = jobs[0][1]
        City.objects.filter(pk=code).update(next_check=timezone.now() + timedelta(seconds=30))

        def stop(*args, progress, **kwargs):
            progress("Downloading 2026-01-01 to 2026-01-02")
            self.assertIn(code, TaskRun.objects.get().summary)
            self.assertIn("Downloading", TaskRun.objects.get().summary)
            self.assertGreater(
                City.objects.get(pk=code).next_check, timezone.now() + timedelta(minutes=34)
            )
            raise TimeoutError

        with patch("core.tasks.synchronize", side_effect=stop), self.assertLogs("core.tasks"):
            refresh.apply(args=jobs[0])
        self.assertIn("2026-01-02", City.objects.get(pk=code).import_status)
        self.assertEqual(len(imports()), 1)

    def test_import_exception_does_not_expose_raw_data(self):
        self.client.post(city_run("full"))
        (job,) = queued()
        with (
            patch("core.tasks.synchronize", side_effect=TimeoutError("secret/private-plate")),
            self.assertLogs("core.tasks") as logs,
        ):
            refresh.apply(args=job)
        summary = TaskRun.objects.first().summary
        self.assertIn(CODE, summary)
        self.assertIn("TimeoutError", summary)
        self.assertNotIn(
            "secret", summary + str(logs.output) + City.objects.get(pk=CODE).import_status
        )

    def test_full_request_survives_backoff_and_never_takes_an_active_lease(self):
        self.client.post(city_run("full"))
        (job,) = queued()
        with patch("core.tasks.synchronize", side_effect=ValueError), self.assertLogs("core.tasks"):
            refresh(*job)
        self.client.post(city_run("full"))
        self.assertEqual(queued(), [])
        City.objects.filter(pk=CODE).update(next_check=timezone.now())
        (retry,) = queued()
        with mock_feed():
            refresh(*retry)
        claim = uuid.uuid4()
        City.objects.filter(pk=CODE).update(lease=claim, next_check=self.later)
        self.client.post(city_run("full"))
        city = City.objects.get(pk=CODE)
        self.assertEqual((city.lease, city.next_check), (claim, self.later))
        self.assertIsNone(city.admin_requested_at)

    def test_dc_full_retry_rechecks_unfinished_months_even_with_unchanged_counts(self):
        publish(dc.CODE, prepare(dc.CODE, dict(fixture(), city="Washington, DC")))
        completed = dc_source.previous(MONTH)
        layers = {completed: ("first", 4), MONTH: ("last", 4)}
        city = City.objects.get(pk=dc.CODE)
        city.failures = 1
        city.archive_state = {
            "full": True,
            "pending": True,
            "months": {str(k): list(v) for k, v in layers.items()},
            "remaining": {str(MONTH): ["last", 4]},
        }
        with (
            patch.object(dc_source, "months", return_value=layers),
            patch.object(dc, "fetch_streets", side_effect=streets),
            patch.object(dc, "fetch_tickets", return_value=[]) as fetch,
        ):
            dc_download(city, True, None)
        fetch.assert_called_once_with({MONTH: ("last", 4)}, fresh=True)

    def test_city_checks_are_scoped_grouped_and_not_limited_to_one_dispatch(self):
        inactive = User.objects.create_user(
            **dict(PROFILE, email="off@example.invalid"), is_active=False
        )
        claim = uuid.uuid4()
        for user, code, plate, lease in [
            (inactive, CODE, "INACTIVE", None),
            (self.owner, CODE, "BUSY", claim),
            (self.owner, nyc.CODE, "ELSEWHERE", None),
            (self.admin, CODE, self.car.plate, None),
            *((self.owner, CODE, f"DEMO{i}", None) for i in range(20)),
        ]:
            Vehicle.objects.create(
                user=user, city_id=code, state="NY", plate=plate, lease=lease, next_check=self.later
            )
        self.assertContains(self.client.get(city_run("plates")), "22 eligible monitors")
        self.client.post(city_run("plates"))
        self.client.post(city_run("plates"))
        self.assertEqual(LogEntry.objects.count(), 1)
        self.assertEqual(Vehicle.objects.filter(next_check=self.later).count(), 3)
        self.assertEqual(Vehicle.objects.get(plate="BUSY").lease, claim)
        jobs = queued()
        self.assertEqual(len(jobs), 20)
        (last,) = queued()
        self.assertEqual(queued(), [])
        self.assertNotIn("DEMO", str([*jobs, last]))
        self.assertIsNone(City.objects.get(pk=CODE).admin_requested_at)

    def test_single_monitor_preserves_privacy_preferences_and_uses_fresh_lookup(self):
        release = timezone.now() - timedelta(days=1)
        car = Vehicle.objects.create(
            user=self.owner,
            city_id=nyc.CODE,
            state="NY",
            plate=self.car.plate,
            license_type="PAS",
            next_check=self.later,
            notifications_enabled=False,
            source_updated_at=release,
            last_success=timezone.now(),
        )
        url = reverse("admin:core_vehicle_run", args=[car.pk, "plates"])
        self.client.post(url, {"enrollment": car.confirmed_at.isoformat()})
        log = LogEntry.objects.get()
        self.assertNotIn(car.plate, log.object_repr + log.change_message)
        (job,) = queued()
        self.assertEqual(job[:2], ["checks", str(car.pk)])
        checker = Mock(return_value=[ROW])
        with (
            patch("core.tasks.nyc_finance.release_time", return_value=release),
            patch.dict("core.tasks.CHECKERS", {nyc.CODE: checker}),
        ):
            refresh(*job)
            refresh(*job)
        checker.assert_called_once_with(car.plate, state="NY", license_type="PAS")
        self.assertEqual(Ticket.objects.get().vehicle, car)
        self.assertFalse(Notification.objects.exists())
        car.refresh_from_db()
        self.assertIsNone(car.admin_requested_at)
        self.assertEqual(car.next_check - car.last_success, timedelta(hours=6))
        self.assertEqual(Vehicle.objects.get(pk=self.car.pk).next_check, self.later)

    def test_replaced_or_inactive_monitor_cannot_be_checked(self):
        Vehicle.objects.update(confirmed_at=timezone.now(), plate="CHANGED")
        self.client.post(self.single, self.confirm)
        self.assertEqual(queued(), [])
        self.car.refresh_from_db()
        self.owner.is_active = False
        self.owner.save()
        self.client.post(self.single, {"enrollment": self.car.confirmed_at.isoformat()})
        self.assertEqual(Vehicle.objects.get().next_check, self.later)
        self.assertFalse(LogEntry.objects.exists())

    def test_withdrawal_after_dispatch_prevents_lookup(self):
        self.client.post(self.single, self.confirm)
        (job,) = queued()
        self.car.delete()
        checker = Mock()
        with patch.dict("core.tasks.CHECKERS", {CODE: checker}):
            refresh(*job)
        checker.assert_not_called()
