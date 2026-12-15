from contextlib import contextmanager
from datetime import UTC, date, datetime, timedelta
from unittest.mock import patch

from django.db import IntegrityError, connection
from django.test import TestCase, override_settings
from django.utils import timezone

from core.archive import synchronize
from core.models import Block, City, PublicViolation
from core.partitions import maintain_archive
from core.providers import syracuse
from core.snapshots import prepare, publish
from core.tasks import dispatch, refresh

from .test_api import CODE, fixture


def feature(number, day, status, location="123 Example Street"):
    return {
        "attributes": {
            "ObjectId": number,
            "ticket_number": f"TEST-{number}",
            "issued_date": int(datetime.fromisoformat(day).replace(tzinfo=UTC).timestamp() * 1000)
            if day
            else None,
            "location": location,
            "status": status,
            "description": "Meter",
            "amount": 30,
        },
        "geometry": {"x": -76, "y": 43},
    }


def records():
    return [
        feature(1, "2023-01-01", "Paid"),
        feature(2, "2026-01-05", "Adjudication Dismissed"),
        feature(3, "2026-01-06", "Void Approved"),
        feature(4, "2026-01-07", "Void Pending"),
        feature(5, "2026-01-08", "Appeal Approved"),
        feature(6, "2026-01-09", "Cancelled"),
        feature(7, "2026-01-10", "Issued", None),
        feature(8, "2026-02-02", "Issued"),
        feature(9, None, None),
    ]


@contextmanager
def mock_feed(rows=None, version=1):
    streets = [
        {
            "properties": {"STREET_NAM": "Example St", "BLOCK": 100},
            "geometry": {"type": "LineString", "coordinates": [[-76, 43], [-76.1, 43]]},
        }
    ]
    with (
        patch.object(syracuse, "HISTORICAL_YEARS", ()),
        patch.object(syracuse, "revision", return_value=version),
        patch.object(
            syracuse, "older_counts", return_value={date(2023, 1, 1): 1, date(2026, 1, 1): 6}
        ),
        patch.object(syracuse, "fetch_streets", return_value=streets),
        patch.object(syracuse, "fetch_tickets", return_value=records() if rows is None else rows),
    ):
        yield


class FullHistory(TestCase):
    @classmethod
    def setUpTestData(cls):
        publish(CODE, prepare(CODE, fixture()))

    def test_full_archive_and_all_outcome_masks(self):
        with mock_feed():
            summary = synchronize(CODE)
        self.assertEqual(PublicViolation.objects.count(), 9)
        self.assertEqual(summary["tickets"], 5)
        self.assertEqual(summary["history"]["window_total"], 6)
        self.assertEqual(summary["history"]["window_unmapped"], 1)
        self.assertEqual(set(Block.objects.get().slots), {"0", "24", "48", "72", "96"})
        self.assertEqual(PublicViolation.objects.get(ticket_number="TEST-2").feature, records()[1])
        self.assertNotIn(b"TEST-", bytes(City.objects.get().snapshot))

    def test_repeated_sync_updates_and_retains_withdrawn_rows(self):
        with mock_feed():
            synchronize(CODE)
        rows = records()
        original = PublicViolation.objects.get(ticket_number="TEST-2")
        rows[1]["attributes"].update(ObjectId=77, status="Void Approved")
        del rows[2]
        with mock_feed(rows):
            synchronize(CODE, full=True)
            summary = synchronize(CODE)
        original.refresh_from_db()
        self.assertEqual(original.status, "Void Approved")
        self.assertEqual(original.feature["attributes"]["ObjectId"], 77)
        self.assertFalse(PublicViolation.objects.get(ticket_number="TEST-3").in_feed)
        self.assertEqual(summary["history"]["retained"], 9)
        self.assertEqual(summary["history"]["published"], 8)
        self.assertEqual(summary["tickets"], 4)

    def test_failed_import_and_stale_claim_cannot_replace_good_data(self):
        with mock_feed():
            synchronize(CODE)
        version = City.objects.get().revision
        with mock_feed(records()[:1]), self.assertRaises(ValueError):
            synchronize(CODE, full=True)
        with mock_feed(records() + [records()[0]]), self.assertRaises(IntegrityError):
            synchronize(CODE, full=True)
        with mock_feed([]):
            self.assertIsNone(synchronize(CODE, claim="expired"))
        self.assertEqual(PublicViolation.objects.filter(in_feed=True).count(), 9)
        self.assertEqual(City.objects.get().revision, version)

    @override_settings(SYNC_PUBLIC=True)
    @patch("core.tasks.nightly_window", return_value=True)
    def test_retry_and_recovery(self, window):
        with patch("core.tasks.refresh.apply_async") as send:
            dispatch()
            args = send.call_args.kwargs["args"]
        with (
            patch("core.tasks.synchronize", side_effect=RuntimeError),
            self.assertLogs("core.tasks"),
        ):
            refresh(*args)
        self.assertEqual(City.objects.get().failures, 1)
        self.assertEqual(Block.objects.count(), 2)
        City.objects.update(next_check=timezone.now() - timedelta(seconds=1))
        with patch("core.tasks.refresh.apply_async") as send:
            dispatch()
            args = send.call_args.kwargs["args"]

        with mock_feed():
            refresh(*args)
        self.assertEqual(City.objects.get().failures, 0)
        self.assertIsNotNone(City.objects.get().last_success)

    def test_date_correction_repartitions_without_changing_ticket_identity(self):
        with mock_feed():
            synchronize(CODE)
        original = PublicViolation.objects.get(ticket_number="TEST-2")
        unknown = PublicViolation.objects.get(ticket_number="TEST-9")
        rows = records()
        rows[1] = feature(2, "2025-12-31", "Void Approved")
        rows[8] = feature(9, "2018-03-10", "Issued")
        with mock_feed(rows):
            synchronize(CODE, full=True)
        original.refresh_from_db()
        unknown.refresh_from_db()
        self.assertEqual(str(original.issued_on), "2025-12-31")
        self.assertEqual(str(unknown.issued_on), "2018-03-10")
        self.assertEqual(PublicViolation.objects.count(), 9)
        with connection.cursor() as cursor:
            cursor.execute("SELECT count(*) FROM core_publicviolation_default")
            self.assertEqual(cursor.fetchone()[0], 0)
        rows[1] = feature(2, None, "Void Approved")
        with mock_feed(rows):
            synchronize(CODE, full=True)
        original.refresh_from_db()
        self.assertIsNone(original.issued_on)
        with connection.cursor() as cursor:
            cursor.execute("SELECT id FROM core_publicviolation_default")
            self.assertEqual(cursor.fetchall(), [(original.id,)])

    def test_partition_policy_and_pruning(self):
        maintain_archive()
        with connection.cursor() as cursor:
            cursor.execute("""
              SELECT (partition_interval::interval=interval '1 month'), premake,
                     infinite_time_partitions,retention
              FROM partman.part_config WHERE parent_table='public.core_publicviolation'
            """)
            self.assertEqual(cursor.fetchone(), (True, 4, True, None))
            cursor.execute("SELECT current_date")
            day = cursor.fetchone()[0]
            cursor.execute(
                "EXPLAIN SELECT feature FROM core_publicviolation WHERE issued_on = %s", [day]
            )
            plan = " ".join(line[0] for line in cursor)
            self.assertIn(f"core_publicviolation_p{day:%Y%m}01", plan)
            self.assertNotIn("Append", plan)

    def test_same_ticket_numbers_across_cities_are_independent(self):
        other = "us-ca-example"
        publish(
            other,
            prepare(other, fixture() | {"city": "Example, CA", "timeZone": "America/Los_Angeles"}),
        )
        build = syracuse.build

        def example_map(*args):
            return build(*args) | {"city": "Example, CA", "timeZone": "America/Los_Angeles"}

        with mock_feed():
            with (
                patch.dict("core.archive.IMPORTERS", {other: syracuse}),
                patch.object(syracuse, "build", side_effect=example_map),
            ):
                synchronize(other)
            synchronize(CODE)
        with mock_feed([row for row in records() if row["attributes"]["ObjectId"] != 2]):
            synchronize(CODE, full=True)
        self.assertEqual(PublicViolation.objects.filter(ticket_number="TEST-2").count(), 2)
        self.assertTrue(PublicViolation.objects.get(city_id=other, ticket_number="TEST-2").in_feed)
        self.assertFalse(PublicViolation.objects.get(city_id=CODE, ticket_number="TEST-2").in_feed)
