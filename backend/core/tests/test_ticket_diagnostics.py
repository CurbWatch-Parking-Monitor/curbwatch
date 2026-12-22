"""Exercise the actual SDK serialization with fictional responses and no network."""

import uuid
from datetime import timedelta
from functools import partial
from unittest.mock import patch

import sentry_sdk
from django.contrib.auth.models import Permission
from django.core.cache import cache
from django.test import SimpleTestCase, TestCase, override_settings
from django.urls import reverse
from django.utils import timezone

from config.monitoring import _filter_error
from core.models import Delivery, Notification, Ticket, User, Vehicle
from core.providers import dc_portal as dc
from core.providers import montgomery, montgomery_portal, new_york_city, washington_dc
from core.providers import nyc_finance as nyc
from core.providers import ticket_diagnostics as diagnostics
from core.providers.syracuse_portal import PortalError
from core.snapshots import prepare, publish
from core.tasks import refresh

from .test_api import CACHE, PROFILE, fixture
from .test_dc_portal import input_page, results
from .test_montgomery import form as county_form
from .test_nyc import IDENTITY, ROW


@override_settings(CACHES=CACHE)
class TicketDiagnostics(SimpleTestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        self.events = events = []

        class MemoryTransport(sentry_sdk.Transport):
            def capture_envelope(self, envelope):
                events.append(envelope.get_event())

        self.client = sentry_sdk.Client(
            dsn="https://test@example.invalid/1",
            default_integrations=False,
            transport=MemoryTransport,
            before_send=_filter_error,
            environment="production",
            attach_stacktrace=True,
        )
        self.addCleanup(self.client.close)
        scope = self.enterContext(sentry_sdk.new_scope())
        scope.set_client(self.client)
        scope.set_user({"id": "private-user"})
        scope.set_extra("celery-job", {"args": ["private-vehicle"]})
        scope.set_tag("private-request", "private-url")

    def tearDown(self):
        for event in self.events:
            self.assertFalse(event.get("threads", {}).get("values"))
            for key in ("request", "exception", "user", "breadcrumbs", "stacktrace"):
                self.assertNotIn(key, event)
            self.assertEqual(set(event["extra"]), {"returned", "parsed", "unknown"})
            for secret in (
                "private-",
                "DEMO123",
                "123456789",
                "EXAMPLE ST",
                "00TEST",
                "0000000001",
                "STREET CLEANING",
                "225.50",
                "<form",
            ):
                self.assertNotIn(secret, str(event))

    def signals(self):
        return [event["tags"]["signal"] for event in self.events]

    def dc(self, html):
        return dc.tickets(dc.Page(html), "DEMO123", "MD")

    def nyc(self, *rows):
        count = [{"n": str(len(rows))}]
        with patch.object(nyc.nyc_source, "query", side_effect=[count, list(rows), count]):
            return nyc.check(**IDENTITY)

    def test_first_verified_positive_is_shared_by_city_and_parser_version(self):
        for _ in range(2):
            self.assertEqual(len(self.dc(results())), 2)
            self.assertEqual(len(self.nyc(ROW)), 1)
        self.assertEqual(self.signals(), ["DC_TICKET_PARSE_SUCCESS", "NYC_TICKET_PARSE_SUCCESS"])
        self.assertEqual(self.events[0]["extra"], {"returned": 2, "parsed": 2, "unknown": 0})
        self.assertEqual(self.events[0]["level"], "info")
        with patch.dict(diagnostics.PARSER_VERSION, DC=2):
            self.dc(results())
        self.assertEqual(len(self.events), 3)
        self.assertNotEqual(self.events[0]["fingerprint"], self.events[2]["fingerprint"])

    def test_verified_empty_camera_and_non_parser_failures_are_silent(self):
        self.assertEqual(self.dc(input_page(["Plate is not found"])), [])
        self.assertEqual(self.nyc(), [])
        for label in ("RED LIGHT", "PHTO SCHOOL ZN SPEED VIOLATION", "NO PARKING-MTA CAMERA"):
            self.assertEqual(self.nyc(dict(ROW, violation=label)), [])
        with self.assertRaises(PortalError):
            self.dc(input_page([dc.CAPTCHA_ERROR]))
        with (
            patch.object(nyc.nyc_source, "query", side_effect=TimeoutError),
            self.assertRaises(TimeoutError),
        ):
            nyc.check(**IDENTITY)
        self.assertEqual(self.events, [])

    def test_dc_changed_layout_and_inconsistent_totals_are_distinct_failures(self):
        for _ in range(2):
            with self.assertRaises(PortalError):
                self.dc(results().replace("Ticket&nbsp;Number", "Citation"))
        with self.assertRaises(PortalError):
            self.dc(results().replace('value="225.50"', 'value="100.00"'))
        with self.assertRaises(PortalError):
            self.dc(input_page())
        self.assertEqual(
            self.signals(),
            ["DC_TICKET_PARSE_FAILED", "DC_TICKET_PARSE_FAILED", "DC_UNEXPECTED_RESPONSE"],
        )
        self.assertEqual(self.events[0]["tags"]["stage"], "table layout")
        self.assertEqual(self.events[0]["extra"], {"returned": 2, "parsed": 0, "unknown": 0})
        self.assertEqual(self.events[1]["extra"]["parsed"], 2)
        self.assertEqual(self.events[1]["tags"]["stage"], "result totals")
        self.assertTrue(all(event["level"] == "error" for event in self.events))

    def test_dc_visible_rows_override_missing_counts_or_a_contradictory_empty_message(self):
        with self.assertRaises(PortalError):
            self.dc(results().replace("ticketTotalPayment", "renamed"))
        with self.assertRaises(PortalError):
            self.dc(input_page(["Plate is not found"]) + results())
        self.assertEqual(self.signals(), ["DC_TICKET_PARSE_FAILED"] * 2)
        self.assertIsNone(self.events[0]["extra"]["returned"])
        self.assertEqual(self.events[0]["extra"]["parsed"], 2)

    def test_montgomery_sends_counts_only_and_deduplicates_positive_results(self):
        def lookup(html):
            return montgomery_portal.tickets(dc.Page(html), "DEMO123", "MD")

        for _ in range(2):
            self.assertEqual(len(lookup(results())), 2)
        for html in (results().replace("Ticket&nbsp;Number", "Citation"), "<html></html>"):
            with self.assertRaises(PortalError):
                lookup(html)
        self.assertEqual(
            self.signals(),
            [
                "MONTGOMERY_TICKET_PARSE_SUCCESS",
                "MONTGOMERY_TICKET_PARSE_FAILED",
                "MONTGOMERY_UNEXPECTED_RESPONSE",
            ],
        )
        self.assertEqual(self.events[1]["extra"], {"returned": 2, "parsed": 0, "unknown": 0})

    def test_nyc_unverified_pages_never_claim_a_positive(self):
        one, two = [{"n": "1"}], [{"n": "2"}]
        for replies in (
            [[{"n": 0.5}]],
            [two, [ROW]],
            [one, [dict(ROW, plate="private-plate")]],
            [one, [dict(ROW, amount_due="private-amount")]],
            [one, [ROW], two],
        ):
            with (
                patch.object(nyc.nyc_source, "query", side_effect=replies),
                self.assertRaises(ValueError),
            ):
                nyc.check(**IDENTITY)
        self.assertEqual(
            self.signals(), ["NYC_UNEXPECTED_RESPONSE"] + ["NYC_TICKET_PARSE_FAILED"] * 4
        )
        self.nyc(ROW)
        self.assertEqual(self.signals()[-1], "NYC_TICKET_PARSE_SUCCESS")

    def test_nyc_distinguishes_unknown_labels_from_missing_fields(self):
        unknown = dict(ROW, violation="private-new-category", summons_number="0000000002")
        self.assertEqual(self.nyc(ROW, unknown), [nyc.normalize(ROW)])
        with self.assertRaises(ValueError):
            self.nyc(unknown)
        renamed = ROW.copy()
        renamed["violation_text"] = renamed.pop("violation")
        with self.assertRaises(ValueError):
            self.nyc(renamed)
        self.assertEqual(self.signals(), ["NYC_UNKNOWN_VIOLATION", "NYC_TICKET_PARSE_FAILED"])
        self.assertEqual(self.events[0]["level"], "warning")
        self.assertEqual(self.events[0]["extra"], {"returned": 2, "parsed": 1, "unknown": 1})

    def test_retiring_positive_signal_keeps_failure_monitoring(self):
        with patch.object(diagnostics, "AWAITING_VERIFICATION", set()):
            self.dc(results())
            with self.assertRaises(PortalError):
                self.dc(results().replace("MDDEMO123", "NYDEMO123"))
        self.assertEqual(self.signals(), ["DC_TICKET_PARSE_FAILED"])

    def test_disabled_reporting_and_outages_preserve_lookup_behavior(self):
        with (
            patch.object(sentry_sdk, "is_initialized", return_value=False),
            patch.object(cache, "add") as add,
        ):
            self.assertEqual(len(self.dc(results())), 2)
            add.assert_not_called()
        for obj, method in ((cache, "add"), (self.client, "capture_event")):
            with patch.object(obj, method, side_effect=RuntimeError("private-failure")):
                self.assertEqual(len(self.dc(results())), 2)
                with self.assertRaisesRegex(PortalError, "invalid balance"):
                    self.dc(results().replace("$25.50", "private-amount"))
        self.assertEqual(self.events, [])


@override_settings(CACHES=CACHE)
class ParserReviewTests(TestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        self.staff = User.objects.create_user(**PROFILE, is_staff=True)
        self.staff.user_permissions.set(
            Permission.objects.filter(codename__in=["view_vehicle", "view_ticket"])
        )
        self.client.force_login(self.staff)
        self.owner = User.objects.create_user(**dict(PROFILE, email="driver@example.invalid"))
        self.enterContext(patch("core.tasks.time.sleep"))
        self.enterContext(patch.object(sentry_sdk, "is_initialized", return_value=True))
        sdk = self.enterContext(patch.object(sentry_sdk, "get_client")).return_value
        sdk.options = {"environment": "test"}
        self.capture = sdk.capture_event

    def vehicle(self, provider, name, **identity):
        publish(provider.CODE, prepare(provider.CODE, dict(fixture(), city=name)))
        return Vehicle.objects.create(user=self.owner, city_id=provider.CODE, **identity)

    def run_check(self, vehicle):
        vehicle.lease = uuid.uuid4()
        vehicle.save(update_fields=["lease"])
        refresh("checks", str(vehicle.pk), str(vehicle.lease))
        vehicle.refresh_from_db()
        self.assertNotIn(str(vehicle.pk), str(self.capture.call_args))

    def review(self, signal):
        url = reverse("admin:core_vehicle_changelist")
        response = self.client.get(url, {"parser_review": signal})
        self.assertEqual(response.status_code, 200)
        return list(response.context["cl"].result_list)

    def test_fort_collins_review_is_redacted_and_rate_limited_across_states(self):
        vehicle = self.vehicle(washington_dc, "Washington, DC", plate="DEMO123", state="NY")
        signal = diagnostics.FORT_COLLINS_REVIEW
        with self.captureOnCommitCallbacks(execute=True):
            diagnostics.colorado_review(vehicle, diagnostics.CO_ADDED)
            diagnostics.colorado_review(vehicle, signal)
            diagnostics.colorado_review(vehicle, signal)
        self.capture.assert_called_once()
        self.assertEqual(self.review(signal), [vehicle])
        self.assertEqual(self.review(diagnostics.CO_ADDED), [])
        event = self.capture.call_args.args[0]
        self.assertEqual(event["tags"]["signal"], signal)
        for value in [vehicle.plate, str(vehicle.pk), self.owner.email, str(vehicle.confirmed_at)]:
            self.assertNotIn(value, str(event))
        self.owner.is_active = False
        self.owner.save(update_fields=["is_active"])
        self.assertEqual(self.review(signal), [])

    def test_colorado_review_is_local_and_permission_checked(self):
        vehicle = self.vehicle(washington_dc, "Washington, DC", plate="DEMO123", state="CO")
        signal = diagnostics.CO_ADDED
        with self.captureOnCommitCallbacks(execute=True):
            diagnostics.colorado_review(vehicle, signal)
        self.assertEqual(self.review(signal), [vehicle])
        event = self.capture.call_args.args[0]
        self.assertEqual(event["tags"]["signal"], signal)
        for value in [
            vehicle.plate,
            str(vehicle.pk),
            self.owner.email,
            str(vehicle.confirmed_at),
        ]:
            self.assertNotIn(value, str(event))
        self.assertEqual(event["threads"], {"values": []})
        vehicle.confirmed_at = timezone.now()
        vehicle.save(update_fields=["confirmed_at"])
        self.assertEqual(self.review(diagnostics.CO_ADDED), [])
        self.staff.user_permissions.remove(Permission.objects.get(codename="view_ticket"))
        response = self.client.get(
            reverse("admin:core_vehicle_changelist"), {"parser_review": diagnostics.CO_ADDED}
        )
        self.assertEqual(response.status_code, 400)

    def test_verified_empty_check_recovers_retries_and_preserves_saved_tickets(self):
        dc_form = input_page(["Plate is not found"], state="DC").replace(
            "</select>", '<option value="VA">Virginia</option></select>'
        )
        for provider, name, parser, html in (
            (washington_dc, "Washington, DC", dc, dc_form),
            (
                montgomery,
                montgomery.NAME,
                montgomery_portal,
                county_form("DEMO123", "Plate is not found"),
            ),
        ):
            with self.subTest(city=provider.CODE):
                vehicle = self.vehicle(provider, name, plate="DEMO123", state="VA", failures=6)
                saved = Ticket.objects.create(
                    vehicle=vehicle, number="123456789", details={"balance_cents": 500}
                )

                checker = partial(parser.tickets, dc.Page(html))

                with patch.dict("core.tasks.CHECKERS", {provider.CODE: checker}):
                    self.run_check(vehicle)
                self.assertEqual(vehicle.failures, 0)
                self.assertIsNotNone(vehicle.last_success)
                self.assertIsNone(vehicle.lease)
                saved.refresh_from_db()
                self.assertEqual(saved.details, {"balance_cents": 500})
        self.assertFalse(Notification.objects.exists())
        self.capture.assert_not_called()

    def test_dc_review_requires_matching_registration_and_ticket_access(self):
        vehicle = self.vehicle(washington_dc, "Washington, DC", plate="DEMO123", state="MD")
        signal = "DC_TICKET_PARSE_FAILED"

        def checker(plate, state):
            return dc.tickets(dc.Page(html), plate, state)

        self.enterContext(patch.dict("core.tasks.CHECKERS", {washington_dc.CODE: checker}))
        html = results().replace("MDDEMO123", "NYDEMO123")
        self.run_check(vehicle)
        self.assertEqual(self.review(signal), [])
        html = results().replace("Ticket&nbsp;Number", "Citation")
        self.run_check(vehicle)
        self.assertEqual(self.review(signal), [vehicle])
        self.assertEqual(
            cache.get(diagnostics.review_key(signal)), (vehicle.pk, vehicle.confirmed_at)
        )
        self.assertIsNone(vehicle.last_success)
        self.assertFalse(Ticket.objects.exists())
        html = results()
        self.run_check(vehicle)
        self.assertEqual(self.review("DC_TICKET_PARSE_SUCCESS"), [vehicle])
        self.assertEqual(Ticket.objects.count(), 2)
        self.assertFalse(Delivery.objects.exists())
        vehicle.confirmed_at = timezone.now() + timedelta(seconds=1)
        vehicle.save(update_fields=["confirmed_at"])
        self.assertEqual(self.review(signal), [])
        self.staff.user_permissions.remove(Permission.objects.get(codename="view_ticket"))
        url = reverse("admin:core_vehicle_changelist")
        self.assertNotContains(self.client.get(url), "Ticket parser review")
        self.assertEqual(self.client.get(url, {"parser_review": signal}).status_code, 400)

    def test_montgomery_review_only_for_matching_registration(self):
        vehicle = self.vehicle(montgomery, montgomery.NAME, plate="DEMO123", state="MD")

        def checker(plate, state):
            return montgomery_portal.tickets(dc.Page(html), plate, state)

        self.enterContext(patch.dict("core.tasks.CHECKERS", {montgomery.CODE: checker}))
        failed = "MONTGOMERY_TICKET_PARSE_FAILED"
        html = results().replace("MDDEMO123", "VADEMO123")
        self.run_check(vehicle)
        self.assertEqual(self.review(failed), [])
        html = (
            results()
            .replace("Ticket&nbsp;Number", "Citation")
            .replace("ticketTotalPayment", "renamed")
        )
        self.run_check(vehicle)
        self.assertEqual(self.review(failed), [vehicle])
        self.assertIsNone(vehicle.last_success)
        self.assertFalse(Ticket.objects.exists())
        html = results()
        self.run_check(vehicle)
        self.assertEqual(self.review("MONTGOMERY_TICKET_PARSE_SUCCESS"), [vehicle])
        self.assertEqual(Ticket.objects.count(), 2)
        first_success = vehicle.last_success
        self.assertIsNotNone(first_success)
        html = results().replace('value="225.50"', 'value="12.34"')
        self.run_check(vehicle)
        self.assertEqual(vehicle.last_success, first_success)
        self.assertEqual(Ticket.objects.count(), 2)
        self.assertFalse(Delivery.objects.exists())

    @patch.object(sentry_sdk, "is_initialized", return_value=False)
    def test_county_first_positive_is_reviewable_without_sentry(self, initialized):
        vehicle = self.vehicle(montgomery, montgomery.NAME, plate="DEMO123", state="MD")

        def checker(plate, state):
            return montgomery_portal.tickets(dc.Page(results()), plate, state)

        signal = "MONTGOMERY_TICKET_PARSE_SUCCESS"
        with (
            patch.dict("core.tasks.CHECKERS", {montgomery.CODE: checker}),
            self.assertLogs(diagnostics.__name__, level="WARNING") as logs,
        ):
            self.run_check(vehicle)
            self.run_check(vehicle)
        self.assertEqual(
            [r.getMessage() for r in logs.records], [f"{signal} returned=2 parsed=2 unknown=0"]
        )
        self.capture.assert_not_called()
        self.assertEqual(self.review(signal), [vehicle])

    def test_nyc_ambiguous_result_preserves_last_success_and_does_not_notify(self):
        vehicle = self.vehicle(new_york_city, "New York City, NY", **IDENTITY)
        count = [{"n": "1"}]
        release = timezone.now() - timedelta(days=2)
        self.enterContext(
            patch.object(nyc, "release_time", side_effect=[release, release + timedelta(days=1)])
        )
        with patch.object(nyc.nyc_source, "query", side_effect=[count, [ROW], count]):
            self.run_check(vehicle)
        last_success = vehicle.last_success
        self.assertIsNotNone(last_success)
        self.assertEqual(self.review("NYC_TICKET_PARSE_SUCCESS"), [vehicle])
        unknown = dict(ROW, violation="unrecognized", amount_due="0")
        with patch.object(nyc.nyc_source, "query", side_effect=[count, [unknown], count]):
            self.run_check(vehicle)
        self.assertEqual(self.review("NYC_UNKNOWN_VIOLATION"), [vehicle])
        self.assertEqual(vehicle.failures, 1)
        self.assertEqual(vehicle.last_success, last_success)
        self.assertEqual(vehicle.source_updated_at, release)
        self.assertEqual(Ticket.objects.get().details["balance_cents"], 2550)
        self.assertEqual(Notification.objects.count(), 1)
        self.assertFalse(Delivery.objects.exists())
        self.owner.is_active = False
        self.owner.save(update_fields=["is_active"])
        self.assertEqual(self.review("NYC_UNKNOWN_VIOLATION"), [])
