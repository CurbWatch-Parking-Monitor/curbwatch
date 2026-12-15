import json
import uuid
from datetime import date, timedelta
from unittest.mock import Mock, patch

from django.core.cache import cache
from django.test import SimpleTestCase, override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.archive import synchronize
from core.models import City, Notification, PublicViolation, Ticket, User, Vehicle
from core.providers import new_york_city as nyc
from core.providers import nyc_finance as finance
from core.providers import nyc_source as source
from core.public_imports import Download
from core.snapshots import prepare, publish
from core.tasks import refresh

from .test_api import API, CACHE, PROFILE, fixture

ROAD = (
    "7",
    "4",
    "412345",
    "71 ROAD",
    "72-001",
    "73-099",
    "72-002",
    "73-098",
    "1",
    "2",
    "MULTILINESTRING ((-73.9 40.71, -73.91 40.72))",
)
ISSUE = ("1000000001", "2026-09-30", "21", "Q", "12345", "", "", "71st Rd", "73-02", "1200P")
END = date(2026, 9, 30)
START = END - timedelta(days=363)
IDENTITY = dict(plate="00TEST", state="NY", license_type="PAS")
ROW = dict(
    IDENTITY,
    summons_number="0000000001",
    violation="NO PARKING-STREET CLEANING",
    issue_date="09/30/2026",
    violation_time="12:00P",
    amount_due="25.50",
)


class MapTests(SimpleTestCase):
    def test_queens_alias_parity_conflict_ambiguity(self):
        streets = nyc.StreetIndex([ROAD])

        def locate(number, name="71st Road", borough="4", code="12345"):
            return streets.resolve(borough, code, "", "", name, number)[0]

        self.assertEqual(locate("73-02"), 7)
        self.assertEqual(locate("72-001", code="0"), 7)
        self.assertIsNone(locate("7302"))
        self.assertIsNone(locate("72-000"))
        self.assertIsNone(locate("73-02", borough="1"))
        self.assertIsNone(locate("73-02", "71 Street"))
        streets = nyc.StreetIndex([ROAD, ("9", *ROAD[1:])])
        self.assertIsNone(locate("73-02"))

    def test_masks_and_segment_keys(self):
        second = ("1000000002", *ISSUE[1:])
        camera = ("1000000003", ISSUE[1], "36", *ISSUE[3:])
        early = ("1000000004", "2025-10-08", *ISSUE[2:])
        data, report = nyc.build(
            nyc.StreetIndex([ROAD]), [ISSUE, second, camera, early], START, END
        )
        self.assertEqual(report["eligible"], 3)
        self.assertEqual(report["mapped"], 3)
        street = data["streets"][0]
        self.assertEqual(street["name"], "71 ROAD · Queens")
        self.assertEqual(street["blocks"][0]["slots"], [(60, 1 + (1 << 51))])
        self.assertNotIn(ISSUE[0], json.dumps(data))
        key = prepare(nyc.CODE, data)[1][0].key
        street["name"] = "71 RD · Queens"
        self.assertEqual(key, prepare(nyc.CODE, data)[1][0].key)
        with self.assertRaises(ValueError):
            nyc.build(nyc.StreetIndex([ROAD]), [ISSUE, ISSUE], START, END)
        self.assertEqual(nyc.local_hour("1200A"), 0)
        self.assertIsNone(nyc.local_hour("1160A"))

    def test_reject_partial_data(self):
        counts = {(END - timedelta(days=i)).isoformat(): 7000 for i in range(-30, 30)}
        self.assertEqual(source.closed_month(date(2026, 11, 12), counts), END)
        counts[END.isoformat()] = 200
        with self.assertRaises(ValueError):
            source.closed_month(date(2026, 11, 12), counts)
        path = Mock()
        with patch.object(source, "rows", return_value=[ISSUE]), self.assertRaises(ValueError):
            list(source.verified_rows(path, 2))
        path.unlink.assert_called_once()
        with (
            patch.object(source, "download", return_value=[]),
            patch.object(source, "count", return_value=1),
            patch.object(source, "versions", return_value={"a": 3}),
            self.assertRaises(ValueError),
        ):
            source.verified_files(START, END, {"a": 2})


class FinanceTests(SimpleTestCase):
    def test_blank_balance_and_camera(self):
        ticket = finance.normalize(ROW)
        self.assertEqual(ticket["balance_cents"], 2550)
        self.assertEqual(ticket["ticket_number"], "0000000001")
        self.assertEqual(ticket["issued_at"], "2026-09-30T12:00:00-04:00")
        self.assertIsNone(finance.normalize(dict(ROW, amount_due=""))["balance_cents"])
        self.assertEqual(finance.normalize(dict(ROW, amount_due="0"))["balance_cents"], 0)
        for description in (
            "PHTO SCHOOL ZN SPEED VIOLATION",
            "RED LIGHT",
            "UNKNOWN",
            None,
            "NO PARKING-MTA CAMERA",
        ):
            self.assertIsNone(finance.normalize(dict(ROW, violation=description)))
        for amount in ("NaN", "10.123"):
            with self.assertRaises(ValueError):
                finance.cents(amount)
        for invalid in ("UNKNOWN", "0000", "NO PLATE", "AA-BB"):
            self.assertFalse(finance.valid_plate(invalid))

    @override_settings(CACHES=CACHE)
    def test_metadata_shared(self):
        cache.clear()
        with patch.object(source, "metadata", return_value=1700000000) as metadata:
            self.assertEqual(finance.release_time(), finance.release_time())
            metadata.assert_called_once_with(finance.DATASET)
        cache.clear()

    def lookup(self, *responses):
        with patch.object(source, "query", side_effect=responses) as get:
            rows = finance.check(**IDENTITY)
            for call in get.call_args_list:
                for key, value in IDENTITY.items():
                    self.assertEqual(call.kwargs[key], value)
            return rows

    @patch.object(finance, "PAGE", 1)
    def test_pages_and_identity(self):
        count = [dict(n="2")]
        blank = dict(ROW, summons_number="0000000002", violation=None)
        self.assertEqual(self.lookup(count, [blank], [ROW], count), [finance.normalize(ROW)])
        self.assertEqual(
            len(self.lookup(count, [ROW], [dict(ROW, summons_number="0000000002")], count)), 2
        )
        for invalid in (
            dict(ROW, state="NJ"),
            dict(ROW, license_type="COM"),
            dict(ROW, plate="0TEST"),
            ROW,
        ):
            with self.assertRaises(ValueError):
                self.lookup(count, [ROW], [invalid], count)
        with self.assertRaises(ValueError):
            self.lookup(count, [ROW], [])
        with self.assertRaises(ValueError):
            self.lookup([dict(n=1)], [ROW], count)


@override_settings(CACHES=CACHE, ENABLE_CHECKS=True, ENABLE_NYC_CHECKS=True)
class NYCTests(APITestCase):
    def setUp(self):
        cache.clear()
        self.data = dict(fixture(), city="New York City, NY")
        publish(nyc.CODE, prepare(nyc.CODE, self.data))
        self.user = User.objects.create_user(**PROFILE)
        self.client.force_authenticate(self.user)
        self.url = API + "vehicles/"

    def enroll(self, **changes):
        data = dict(IDENTITY, city=nyc.CODE, confirmed=True)
        return self.client.post(self.url, data | changes, format="json").status_code

    def test_enrollment(self):
        with self.settings(ENABLE_NYC_CHECKS=False):
            self.assertEqual(self.enroll(), 400)
            self.assertFalse(self.client.get(API + "cities/").json()["results"][0]["ticket_checks"])
        for kwargs in (
            dict(confirmed=False),
            dict(license_type=""),
            dict(license_type="ZZZ"),
            dict(state="XX"),
            dict(plate="NO-PLATE"),
        ):
            self.assertEqual(self.enroll(**kwargs), 400)
        self.assertEqual(self.enroll(), 201)
        self.assertEqual(self.enroll(license_type="pas"), 400)
        self.assertEqual(self.enroll(license_type="COM"), 201)
        self.assertEqual(Vehicle.objects.count(), 2)

    @patch("core.tasks.time.sleep")
    @patch("core.tasks.queue_event")
    @patch.object(finance, "release_time")
    def test_release_reconciliation(self, release, send, sleep):
        self.assertEqual(self.enroll(), 201)
        vehicle = Vehicle.objects.get()
        checker = Mock(return_value=[finance.normalize(ROW)])

        def run():
            claim = uuid.uuid4()
            Vehicle.objects.filter(pk=vehicle.id).update(lease=claim)
            with patch.dict("core.tasks.CHECKERS", {nyc.CODE: checker}):
                refresh("checks", str(vehicle.pk), str(claim))
                refresh("checks", str(vehicle.pk), str(claim))
            vehicle.refresh_from_db()

        release.return_value = timezone.now() - timedelta(days=5)
        run()
        checker.assert_called_once_with("00TEST", state="NY", license_type="PAS")
        self.assertEqual(vehicle.next_check - vehicle.last_success, timedelta(hours=6))
        self.assertEqual(vehicle.source_updated_at, release.return_value)
        run()
        self.assertEqual(checker.call_count, 1)
        send.assert_not_called()
        release.return_value += timedelta(days=1)
        checker.side_effect = ValueError("partial")
        run()
        self.assertEqual(vehicle.failures, 1)
        self.assertLess(vehicle.source_updated_at, release.return_value)
        checker.side_effect = None
        checker.return_value = [
            finance.normalize(dict(ROW, amount_due="20")),
            finance.normalize(dict(ROW, summons_number="0000000002")),
        ]
        run()
        self.assertEqual([c.args[1] for c in send.call_args_list], ["ticket_status", "new_ticket"])
        release.return_value += timedelta(days=1)
        run()
        checker.return_value = []
        release.return_value += timedelta(days=1)
        run()
        self.assertEqual(send.call_count, 2)
        self.assertEqual(Notification.objects.count(), 3)
        self.assertEqual(
            Ticket.objects.get(number=ROW["summons_number"]).details["balance_cents"], 2000
        )
        url = API + "tickets/?vehicle=" + str(vehicle.pk)
        self.assertEqual(self.client.get(url).json()["count"], 2)
        self.assertEqual(self.client.get(API + "tickets/?vehicle=bad").status_code, 400)
        self.assertEqual(
            self.client.get(API + "tickets/?vehicle=" + str(uuid.uuid4())).json()["count"], 0
        )
        self.client.force_authenticate(
            User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))
        )
        self.assertEqual(self.client.get(url).json()["count"], 0)
        self.client.force_authenticate(self.user)
        self.assertEqual(self.client.delete(self.url + str(vehicle.id) + "/").status_code, 204)
        self.assertFalse(Ticket.objects.exists())

    @patch.object(nyc, "validate_release")
    @patch("core.archive.nyc_download")
    def test_atomic_sync(self, download, validate):
        def release(rows):
            return Download(rows, nyc.StreetIndex([ROAD]), {"network": 1}, [(END, END)], END)

        download.return_value = release([(*ISSUE, "007012")])
        first = synchronize(nyc.CODE)
        self.assertEqual(first["history"]["retained"], 1)
        self.assertEqual(PublicViolation.objects.get().ticket_number, ISSUE[0])
        self.assertEqual(PublicViolation.objects.get().officer_id, "007012")
        self.assertNotIn(b"007012", bytes(City.objects.get().snapshot))
        self.assertEqual(synchronize(nyc.CODE), first)
        download.return_value = None
        self.assertEqual(synchronize(nyc.CODE), first)
        revision = City.objects.get().revision
        validate.side_effect = ValueError("Insufficient NYC parking coverage")
        download.return_value = release([("999", *ISSUE[1:])])
        with self.assertRaises(ValueError):
            synchronize(nyc.CODE)
        self.assertEqual(City.objects.get().revision, revision)
        self.assertEqual(PublicViolation.objects.get().ticket_number, ISSUE[0])
        self.assertTrue(PublicViolation.objects.get().in_feed)
