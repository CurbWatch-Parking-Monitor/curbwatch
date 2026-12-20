"""Synthetic Baltimore open-data downloads. No driver or payment lookups."""

import uuid
from datetime import UTC, date, datetime, timedelta
from unittest.mock import patch

from django.test import SimpleTestCase, TestCase
from django.utils import timezone

from core.archive import synchronize
from core.enrollment import garage_checkers
from core.import_errors import ImportValidationError
from core.models import Block, City, PublicViolation
from core.providers import baltimore
from core.providers import baltimore_archive as archive
from core.providers import baltimore_source as source
from core.providers.ticket_agencies import BALTIMORE

from .test_maryland import install_agencies

LAST = date(2026, 12, 16)
FIRST = LAST - timedelta(days=364)


def ticket(number, day, address="100 N EXAMPLE ST", code="018"):
    ms = (
        int(datetime(day.year, day.month, day.day, 1, 20, tzinfo=UTC).timestamp() * 1000)
        if day
        else None
    )
    return {
        "attributes": dict(
            Citation=str(number),
            ViolCode=code,
            ViolDate=ms,
            Address=address,
            Description="Meter",
            ViolFine=32,
            GeneralStatus=None,
        )
    }


def road(direction="N", block="100", **overrides):
    return dict(
        attributes=dict(
            dirpre=direction, feanme="EXAMPLE", featype="ST", dirsuf=None, block_num=block
        )
        | overrides,
        geometry={"paths": [[[-76.61, 39.29], [-76.61, 39.30]]]},
    )


class BaltimoreSource(SimpleTestCase):
    def test_wall_time_in_both_seasons(self):
        for day, offset in [(date(2026, 7, 12), -4), (LAST, -5)]:
            row = ticket(1, day)["attributes"]
            self.assertEqual(archive.identify({"attributes": row}), ("1", day, None))
            issued = datetime.fromisoformat(baltimore.ticket(row)["issued_at"])
            self.assertEqual(
                (issued.date(), issued.hour, issued.utcoffset()), (day, 1, timedelta(hours=offset))
            )

    def test_ambiguous_directions_and_unit_blocks(self):
        streets = archive.StreetIndex([road(), road("S"), road("N", "1")])
        self.assertIsNone(streets.resolve("100 EXAMPLE ST"))
        self.assertIsNone(streets.resolve("U/B LOT JFA"))
        self.assertEqual(streets.resolve("U/B EXAMPLE ST"), "0 N EXAMPLE ST")
        self.assertEqual(streets.resolve("N/S 100 BLK N. EXAMPLE ST"), "100 N EXAMPLE ST")
        for code in ["030", "32", "060", "69", "unknown"]:
            with self.assertRaises(ImportValidationError):
                archive.identify(ticket(1, LAST, code=code))

    def test_street_abbreviations_and_omitted_type(self):
        streets = archive.StreetIndex(
            [
                road(None, "3200", feanme="SAINT PAUL"),
                road(None, "3200", feanme="SAINT PAUL", featype="PL"),
                road("W", "1", feanme="MOUNT ROYAL", featype="AVE"),
                road(None, "500", feanme="PARK HEIGHTS", featype="AVE"),
                road("S", "800", feanme="BROADWAY", featype=None),
                road(None, "1700", feanme="THAMES"),
            ]
        )
        for location, expected in [
            ("3200 St. Paul St.", "3200 SAINT PAUL ST"),
            ("3200 ST PAUL PLACE", "3200 SAINT PAUL PL"),
            ("UB W MT ROYAL AV", "0 W MOUNT ROYAL AVE"),
            ("UNIT BLOCK OF W. MT. ROYAL AVENUE", "0 W MOUNT ROYAL AVE"),
            ("500 PARK HGTS AVE", "500 PARK HEIGHTS AVE"),
            ("800 S BROADWAY ST", "800 S BROADWAY"),
            ("O/S 1700 THAMES", "1700 THAMES ST"),
        ]:
            self.assertEqual(streets.resolve(location), expected)
        for location in (
            "3200 ST PAUL",
            "3200 ST PAUL AV",
            "1700 THAMES LOT",
            "UB GARAGE",
            "UB E MT ROYAL AV",
            "THAMES ST",
            "1700 THEMES ST",
            None,
        ):
            self.assertIsNone(streets.resolve(location))

    def test_spanning_centerlines_use_one_segment_and_preserve_direction(self):
        roads = [
            road(None, "900", feanme="ALICEANNA", fraddl=900, toaddl=1098),
            road("N", "1500", feanme="CHARLES", fraddr=1699, toaddr=1501),
            road("S", "1600", feanme="CHARLES"),
            road("N", "1200", fraddl=1255, toaddl=4399, fraddr=0, toaddr=1399),
        ]
        streets = archive.StreetIndex(roads)
        self.assertEqual(len(streets.blocks), 4)
        self.assertEqual(streets.resolve("1000 ALICEANNA ST"), "900 ALICEANNA ST")
        self.assertEqual(streets.resolve("1600 N CHARLES ST"), "1500 N CHARLES ST")
        self.assertEqual(streets.resolve("1600 S CHARLES ST"), "1600 S CHARLES ST")
        for location in ("1600 CHARLES ST", "1600 CHARLES", "1300 EXAMPLE ST", "1100 ALICEANNA ST"):
            self.assertIsNone(streets.resolve(location))
        streets = archive.StreetIndex(roads + [road(None, "1000", feanme="ALICEANNA")])
        self.assertEqual(streets.resolve("1000 ALICEANNA ST"), "1000 ALICEANNA ST")

    def test_empty_historical_quarter_requires_independent_confirmation(self):
        empty = {"objectIds": []}
        gap = (date(2003, 8, 6), date(2003, 11, 3), False, 2)
        valid = [empty, {"count": 0}, {"editingInfo": {"lastEditDate": 2}}]
        with patch.object(source.arcgis, "request", side_effect=valid):
            self.assertEqual(list(source.tickets(*gap)), [])
        for invalid in [
            [{"objectIds": None}],
            [empty | {"exceededTransferLimit": True}],
            [empty, {"count": 1}],
            [empty, {"count": False}],
            [empty, {"count": 0}, {"editingInfo": {"lastEditDate": 3}}],
        ]:
            with (
                patch.object(source.arcgis, "request", side_effect=invalid),
                self.assertRaises(ImportValidationError),
            ):
                list(source.tickets(*gap))

    def test_count_identity_revision_and_public_fields(self):
        row = ticket(1, LAST)
        page = {
            "features": [
                {"attributes": row["attributes"] | dict(ESRI_OID=55, Tag="PRIVATE", State="MD")}
            ]
        }
        ids = {"objectIds": [55]}
        responses = [ids, {"count": 1}, page, ids, {"editingInfo": {"lastEditDate": 2}}]
        with patch.object(source.arcgis, "request", side_effect=responses) as fetch:
            self.assertEqual(list(source.tickets(FIRST, LAST, True, 2)), [row])
        params = fetch.call_args_list[2].kwargs
        self.assertEqual(
            params["outFields"],
            "ESRI_OID,Citation,ViolDate,Address,ViolCode,Description,ViolFine,GeneralStatus",
        )
        self.assertIn("isDeleted", params["where"])
        self.assertIn("ViolDate IS NULL", params["where"])
        self.assertIn("DATE '2026-12-17'", params["where"])
        self.assertNotIn("'030'", params["where"])
        for invalid in [
            [ids, {"count": 2}],
            [ids, {"count": 1}, {"features": []}],
            [*responses[:3], {"objectIds": [56]}],
            [*responses[:4], {"editingInfo": {"lastEditDate": 3}}],
        ]:
            with (
                patch.object(source.arcgis, "request", side_effect=invalid),
                self.assertRaises(ImportValidationError),
            ):
                list(source.tickets(FIRST, LAST, True, 2))


class BaltimoreImport(TestCase):
    def setUp(self):
        install_agencies()
        self.enterContext(patch("core.public_imports.datetime")).now.return_value = datetime(
            2026, 12, 16
        )
        self.rows = [ticket(n, FIRST + timedelta(days=n)) for n in range(365)]
        self.rows.extend(
            [ticket(500, None), ticket(600, LAST - timedelta(days=1), "200 UNKNOWN ST")]
        )
        self.version = self.start_patch("revision", return_value=1)
        self.start_patch("older_counts", side_effect=self.older_counts)
        self.start_patch("coverage", return_value=(FIRST, LAST))
        self.start_patch("roads", return_value=[road()])
        self.download = self.start_patch("tickets", side_effect=self.fetch)

    def older_counts(self, before):
        from collections import Counter

        return Counter(
            day.replace(day=1)
            for _, day, _ in map(archive.identify, self.rows)
            if day and day < before
        )

    def start_patch(self, name, **kwargs):
        p = patch.object(source, name, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def fetch(self, first, last, undated, version):
        for feature in self.rows:
            _, day, _ = archive.identify(feature)
            if (day is None and undated) or (day and first <= day <= last):
                yield feature

    def test_checkpoint_restart_atomic_publication_and_nightly_corrections(self):
        lease = uuid.uuid4()
        City.objects.filter(pk=BALTIMORE).update(lease=lease, admin_requested_at=timezone.now())
        result = synchronize(BALTIMORE, claim=str(lease), full=True)
        self.assertTrue(result["pending"])
        city = City.objects.get(pk=BALTIMORE)
        self.assertIsNone(city.lease)
        self.assertIsNotNone(city.admin_requested_at)
        self.assertIsNone(city.coverage_start)
        self.assertEqual(PublicViolation.objects.count(), 90)
        with patch.object(source, "tickets", side_effect=ImportValidationError("Incomplete")):
            with self.assertRaises(ImportValidationError):
                synchronize(BALTIMORE, full=True)
        self.assertEqual(City.objects.get(pk=BALTIMORE).archive_state, city.archive_state)
        summary = synchronize(BALTIMORE, full=True)
        self.assertEqual(self.download.call_args_list[1].args[0], FIRST + timedelta(days=90))
        self.assertEqual(summary["history"]["published"], 367)
        self.assertEqual(summary["history"]["window_unmapped"], 1)
        self.assertEqual(summary["tickets"], 364)
        self.assertTrue(summary["ticket_only"])
        self.assertNotIn(BALTIMORE, garage_checkers())
        city.refresh_from_db()
        self.assertIsNone(city.admin_requested_at)
        self.assertEqual(
            (city.coverage_start, city.coverage_end), (FIRST, LAST - timedelta(days=1))
        )
        self.assertEqual(Block.objects.get(city_id=BALTIMORE).tickets, 364)
        # The unmatched address contributes to the city total but not the street.
        self.assertEqual(
            city.weekly_street_facts,
            [dict(kind="meter", tickets=8, street="N EXAMPLE ST", street_tickets=7)],
        )
        self.version.return_value = 2
        self.rows.remove(ticket(363, LAST - timedelta(days=1)))
        self.rows[362] = ticket(362, LAST - timedelta(days=2), code="27")
        updated = synchronize(BALTIMORE)
        self.assertEqual(updated["tickets"], 363)
        self.assertEqual(updated["categories"]["Street cleaning"], 1)
        self.assertFalse(PublicViolation.objects.get(ticket_number="363").in_feed)
        self.assertEqual(self.download.call_args_list[-2].args[0], LAST - timedelta(days=119))
        self.assertEqual(self.download.call_args.args[0], LAST - timedelta(days=29))
        self.assertEqual(PublicViolation.objects.count(), 367)
        self.assertEqual(synchronize(BALTIMORE, full=True)["tickets"], 363)

    def test_matching_upgrade_rebuilds_saved_window_once_without_redownloading(self):
        self.rows[1]["attributes"]["Address"] = "100 N EXAMPLE STREET"
        with (
            patch("core.public_imports.BALTIMORE_NETWORK", ""),
            patch.object(archive, "STREET_TYPES", {}),
        ):
            self.assertEqual(synchronize(BALTIMORE)["tickets"], 363)
        archive.address.cache_clear()
        self.download.reset_mock()
        result = synchronize(BALTIMORE)
        self.assertEqual(result["tickets"], 364)
        self.assertEqual(result["history"]["published"], 367)
        self.assertEqual(result["history"]["window_unmapped"], 1)
        self.assertEqual(Block.objects.get(city_id=BALTIMORE).tickets, 364)
        with patch.object(source, "roads") as roads:
            self.assertEqual(synchronize(BALTIMORE)["tickets"], 364)
            roads.assert_not_called()
        self.download.assert_not_called()

    def test_baltimore_status_and_late_arrival_outside_window(self):
        synchronize(BALTIMORE)
        self.rows[300]["attributes"]["GeneralStatus"] = "P"
        self.rows[2]["attributes"]["GeneralStatus"] = "O"
        self.rows.append(ticket(900, FIRST + timedelta(days=2)))
        self.rows.append(ticket(901, LAST + timedelta(days=1)))
        self.start_patch("coverage", return_value=(FIRST, LAST + timedelta(days=1)))
        self.version.return_value = 2
        synchronize(BALTIMORE)
        self.assertEqual(PublicViolation.objects.get(ticket_number="300").status, "P")
        self.assertIsNone(PublicViolation.objects.get(ticket_number="2").status)
        self.assertTrue(PublicViolation.objects.filter(ticket_number="900").exists())
        self.assertTrue(PublicViolation.objects.filter(ticket_number="901").exists())
        self.download.reset_mock()
        synchronize(BALTIMORE)
        self.download.assert_not_called()

    def test_duplicate_does_not_replace_active_map(self):
        synchronize(BALTIMORE)
        before = City.objects.get(pk=BALTIMORE)
        self.version.return_value = 2
        self.rows.append(self.rows[-1])
        with self.assertRaisesRegex(ImportValidationError, "Duplicate"):
            synchronize(BALTIMORE)
        after = City.objects.get(pk=BALTIMORE)
        self.assertEqual(after.revision, before.revision)
        self.assertEqual(after.archive_state["next_date"], str(LAST - timedelta(days=29)))
        self.assertTrue(after.archive_state["pending"])
        self.rows.pop()
        synchronize(BALTIMORE)
        self.assertEqual(self.download.call_args.args[0], LAST - timedelta(days=29))
        self.assertFalse(City.objects.get(pk=BALTIMORE).archive_state["pending"])

    def test_missing_week_does_not_publish_partial_coverage(self):
        self.rows = self.rows[:170] + self.rows[190:]
        with self.assertRaisesRegex(ImportValidationError, "Missing Baltimore parking week"):
            synchronize(BALTIMORE)
        self.assertIsNone(City.objects.get(pk=BALTIMORE).coverage_start)
        self.assertFalse(Block.objects.filter(city_id=BALTIMORE).exists())

    def test_reject_stale_release_before_download(self):
        City.objects.filter(pk=BALTIMORE).update(archive_state={"version": 2})
        with self.assertRaisesRegex(ImportValidationError, "Stale Baltimore"):
            synchronize(BALTIMORE, full=True)
        self.download.assert_not_called()
