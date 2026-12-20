"""Synthetic DC GIS fixtures. No live requests or municipal identifiers."""

import os
import uuid
from datetime import date, datetime, timedelta
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

from django.core.cache import cache
from django.core.management import call_command
from django.test import SimpleTestCase, TestCase, override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.archive import synchronize
from core.models import Block, City, Notification, PublicViolation, Stay, Ticket, User, Vehicle
from core.providers import dc_source as source
from core.providers import washington_dc as dc
from core.snapshots import prepare, publish
from core.tasks import dispatch, refresh

from .test_api import API, CACHE, CODE, PROFILE, fixture

MONTH = date(2026, 10, 1)
END = date(2026, 10, 31)


def feature(**fields):
    return {"attributes": fields}


def ticket(i, day=END, **changes):
    fields = dict(
        TICKET_NUMBER=f"TEST-{i}",
        ISSUE_DATE=int(datetime.combine(day, datetime.min.time(), source.ZONE).timestamp() * 1000),
        ISSUE_TIME="648",
        LOCATION=f"100 BLOCK A ST {dc.QUADRANTS[i]}",
        MAR_ID=i,
        DISPOSITION_DESC="Dismissed",
        VIOLATION_CODE="P173",
        FINE_AMOUNT=50,
    )
    return feature(**(fields | changes))


def streets(extra_addresses=(), split=False):
    centroids, roads = [], []
    for i, quad in dc.QUADRANTS.items():
        centroids.append(
            feature(
                MAR_ID=i,
                BLOCKKEY=i,
                ON_STREET_DISPLAY=f"A STREET {quad}",
                ON_STREET_QUADRANT=quad,
                ADDRESS_RANGE_LOW=100,
                ADDRESS_RANGE_HIGH=199,
                FROM_STREET_DISPLAY="1ST",
                TO_STREET_DISPLAY="2ND",
            )
        )
        lon = -77.01 + i / 100
        roads.append(
            feature(BLOCKKEY=i, STREETNAME="A", STREETTYPE="ST", ROADTYPE=1, QUADRANT=i)
            | {"geometry": {"paths": [[[lon, 38.9], [lon, 38.901]]]}}
        )
    if split:
        centroids[0]["attributes"]["ADDRESS_RANGE_HIGH"] = 149
        centroids.append(
            feature(
                **(
                    centroids[0]["attributes"]
                    | dict(MAR_ID=5, BLOCKKEY=5, ADDRESS_RANGE_LOW=150, ADDRESS_RANGE_HIGH=199)
                )
            )
        )
        roads.append(roads[0] | feature(**(roads[0]["attributes"] | {"BLOCKKEY": 5})))
    return dc.StreetIndex(
        centroids, roads, [feature(MAR_ID=10, BLOCKKEY=1, QUADRANT="NW"), *extra_addresses]
    )


class DCSource(SimpleTestCase):
    def test_modification_time_requires_complete_coverage(self):
        result = {"features": [feature(NMODIFIED=4, LASTMODIFIED=12345)]}
        with patch.object(source, "request", return_value=result) as request:
            self.assertEqual(source.status_revision("layer", 4), 12345)
            self.assertIsNone(source.status_revision("layer", 5))
            request.side_effect = ValueError("No timestamp column")
            self.assertIsNone(source.status_revision("layer", 4))

    def test_catalog_uses_names_and_ignores_boundary(self):
        response = dict(
            layers=[dict(id=1, name="Boundary")],
            tables=[dict(id=47, name="Parking Violations - October 2026")],
        )
        with patch.object(source, "request", return_value=response):
            self.assertEqual(source.catalog(2026), {MONTH: source.PARKING.format(2026) + "/47"})

    def test_year_rollover_placeholders_and_archive_floor(self):
        def catalog(year):
            return {date(year, m, 1): f"{year}-{m}" for m in range(1, 13)}

        counts = {"2026-12": 1, "2026-11": 0}

        def count(url, **kwargs):
            return {"count": counts.get(url.split("/")[0], 90000)}

        with patch.object(source, "catalog", catalog), patch.object(source, "request", count):
            result = source.months(date(2027, 1, 2))
            self.assertEqual(
                (max(result), min(result), len(result)), (MONTH, date(2025, 10, 1), 13)
            )
            floor = date(2025, 8, 1)
            self.assertEqual(min(source.months(date(2027, 1, 2), floor)), floor)
            counts["2026-8"] = 1
            with self.assertRaisesRegex(ValueError, "Incomplete"):
                source.months(date(2027, 1, 2))
            counts["2026-8"] = 20000
            with self.assertRaisesRegex(ValueError, "volume"):
                source.months(date(2027, 1, 2))

    def test_all_history_lists_every_layer_and_defers_older_counts(self):
        def catalog(year):
            return {date(year, m, 1): f"{year}-{m}" for m in range(1, 13)}

        with (
            patch.object(source, "catalog", side_effect=catalog),
            patch.object(source, "layer_count", return_value=90000) as count,
        ):
            result = source.months(date(2026, 12, 1), source.FIRST_MONTH, defer_history=True)
            self.assertEqual(len(result), 215)
            self.assertEqual(result[date(2009, 1, 1)], ("2009-1", None))
            self.assertEqual(result[date(2026, 11, 1)], ("2026-11", 90000))
            self.assertEqual(count.call_count, 13)

    def test_reject_changed_membership_missing_page_and_duplicate_id(self):
        with patch.object(source, "request", return_value={"objectIds": [1, 1]}):
            with self.assertRaisesRegex(ValueError, "IDs"):
                source.membership("example")
        page = {"features": [feature(OBJECTID=1, VALUE="a")]}
        with patch.object(source, "request", return_value=page):
            with self.assertRaisesRegex(ValueError, "page"):
                list(source.records("example", "VALUE", ids=[1, 2]))
        with patch.object(source, "request", side_effect=[page, {"objectIds": [1, 2]}]):
            with self.assertRaisesRegex(ValueError, "membership"):
                list(source.records("example", "VALUE", ids=[1]))

    def test_unstable_contents_and_damaged_cache(self):
        a, b = [feature(VALUE="a")], [feature(VALUE="b")]
        with (
            TemporaryDirectory() as tmp,
            patch.dict(os.environ, DC_CACHE_DIR=tmp),
            patch.object(source, "membership", return_value=[1]),
            patch.object(source, "request", return_value={"count": 1}),
            patch.object(source, "records", side_effect=[a, b, a, a]),
        ):
            path = source.cache_path("example", "VALUE")
            with self.assertRaisesRegex(ValueError, "contents"):
                list(source.extract("example", "VALUE", verify=True))
            self.assertFalse(path.exists())
            self.assertEqual(list(source.extract("example", "VALUE", verify=True)), a)
            path.write_bytes(b"corrupt")
            with self.assertRaises(OSError):
                list(source.extract("example", "VALUE", verify=True))
            self.assertFalse(path.exists())

    def test_every_day_required_and_local_dates(self):
        for day in [date(2026, 3, 8), date(2026, 3, 9), date(2026, 11, 1), date(2026, 11, 2)]:
            self.assertEqual(dc.identify(ticket(1, day))[1], day)
        self.assertEqual(dc.issue_hour(5), 0)
        self.assertEqual(dc.issue_hour("648"), 6)
        for raw in (None, "", 2400, "1160", "-1", "9:30"):
            self.assertIsNone(dc.issue_hour(raw))
        with (
            TemporaryDirectory() as tmp,
            patch.dict(os.environ, DC_CACHE_DIR=tmp),
            patch.object(source, "extract", return_value=[ticket(1, day) for day in (MONTH, END)]),
        ):
            with self.assertRaisesRegex(ValueError, "Incomplete"):
                list(source.monthly_rows(MONTH, ("example", 2), True))

    def test_crosswalk_ambiguity_and_address_ranges(self):
        index = streets(split=True)
        self.assertEqual(index.resolve(dict(MAR_ID=10, LOCATION="119 A St NW")), (1, "address"))
        self.assertEqual(index.resolve(dict(LOCATION="152 A Street NW")), (5, "street_range"))
        for label in ("100 BLOCK A ST NW", "119 A ST", "152 A ST XX"):
            self.assertIsNone(index.resolve(dict(LOCATION=label))[0])
        for label in ("119 A ST SW", "119 B ST NW", "119 B ST SOUTH SIDE", "240 A ST NW"):
            self.assertIsNone(index.resolve(dict(MAR_ID=1, LOCATION=label))[0])
        ambiguous = streets([feature(MAR_ID=10, BLOCKKEY=2, QUADRANT="NE")])
        self.assertIsNone(ambiguous.resolve(dict(MAR_ID=10, LOCATION="119 A ST NW"))[0])
        self.assertEqual(dc.street_name("4 1/2 STREET SW"), "4 1/2 ST SW")

    def test_hour_masks_deduplicate_and_average_known_fines(self):
        rows = [
            ticket(1),
            ticket(1, FINE_AMOUNT=70),
            ticket(1, END - timedelta(days=7), FINE_AMOUNT=None, VIOLATION_CODE="unknown"),
            ticket(1, ISSUE_TIME=2460),
        ]
        report = {}
        snapshot = dc.build(streets(), rows, MONTH, END, report)
        block = next(s for s in snapshot["streets"] if s["name"] == "A ST NW")["blocks"][0]
        self.assertEqual(block["slots"], [(5 * 24 + 6, 3)])
        self.assertEqual((block["tickets"], block["fine"]), (3, 60))
        self.assertEqual(dict(block["cats"])[len(dc.CATEGORIES) - 1], 1)
        self.assertEqual(report["methods"]["invalid_time"], 1)


class DCSeed(TestCase):
    def test_both_default_maps_enter_the_nightly_queue(self):
        publish(CODE, prepare(CODE, fixture()))
        publish(dc.CODE, prepare(dc.CODE, fixture() | {"city": "Washington, DC"}))
        with (
            patch("core.tasks.nightly_window", return_value=True),
            patch("core.tasks.refresh.apply_async") as send,
        ):
            dispatch()
            dispatch()
        self.assertCountEqual(
            [call.kwargs["args"][:2] for call in send.call_args_list],
            [["imports", CODE], ["imports", dc.CODE]],
        )

    def test_upgrade_adds_dc_once_and_preserves_refreshed_map(self):
        publish(CODE, prepare(CODE, fixture()))
        syracuse = City.objects.get(pk=CODE)
        seed = fixture() | {"city": "Washington, DC"}
        with TemporaryDirectory() as tmp:
            path = str(Path(tmp) / "washington-dc.json.gz")
            with patch.object(dc, "stage", return_value=(seed, {})):
                call_command("audit_dc", "--write-seed", path, stdout=StringIO())
            self.assertFalse(City.objects.filter(pk=dc.CODE).exists())
            call_command("import_city", dc.CODE, path, "--if-empty", stdout=StringIO())
            self.assertEqual(City.objects.get(pk=dc.CODE).summary["tickets"], 6)
            self.assertEqual(City.objects.get(pk=CODE).revision, syracuse.revision)

            updated = prepare(dc.CODE, seed | {"generatedAt": "2026-02-03T08:00:00Z"})
            publish(dc.CODE, updated)
            call_command("import_city", dc.CODE, path, "--if-empty", stdout=StringIO())
            self.assertEqual(City.objects.get(pk=dc.CODE).revision, updated[0]["revision"])


@override_settings(CACHES=CACHE)
class DCIntegration(APITestCase):
    def setUp(self):
        self.enterContext(patch("core.tasks.nightly_window", return_value=False))
        cache.clear()
        publish(CODE, prepare(CODE, fixture()))
        self.rows = [ticket(i) for i in dc.QUADRANTS] + [
            ticket(1, date(2025, 10, 1), TICKET_NUMBER="older")
        ]
        self.enterContext(patch.object(source, "status_revision", return_value=1))
        self.months = self.enterContext(
            patch.object(
                source,
                "months",
                return_value={
                    MONTH: ("example", 4),
                    date(2026, 9, 1): ("sept", 1),
                    date(2025, 10, 1): ("older", 1),
                },
            )
        )
        self.enterContext(patch.object(dc, "fetch_streets", return_value=streets()))
        self.enterContext(patch.object(dc, "fetch_tickets", return_value=self.rows))
        synchronize(dc.CODE)

    @patch("core.tasks.time.sleep")
    def test_dc_enrollment_passes_state_and_retries_without_losing_tickets(self, sleep):
        self.client.force_authenticate(User.objects.create_user(**PROFILE))
        cities = self.client.get(API + "cities/").json()["results"]
        self.assertTrue(next(c for c in cities if c["code"] == dc.CODE)["ticket_checks"])
        data = dict(city=dc.CODE, plate="demo-123", state="MD", confirmed=True)
        self.assertEqual(self.client.post(API + "vehicles/", data, format="json").status_code, 201)
        vehicle = Vehicle.objects.get()
        rows = [{"ticket_number": "SYN1", "balance_cents": 2000, "status": "Unknown"}]
        for response in [rows, RuntimeError("synthetic failure"), []]:
            Vehicle.objects.update(next_check=timezone.now())
            with patch("core.tasks.refresh.apply_async") as send:
                dispatch()
                args = send.call_args.kwargs["args"]
            checker = Mock()
            with patch.dict("core.tasks.CHECKERS", {dc.CODE: checker}):
                if isinstance(response, Exception):
                    checker.side_effect = response
                else:
                    checker.return_value = response
                refresh(*args)
                checker.assert_called_once_with("DEMO123", state="MD")
            vehicle.refresh_from_db()
            self.assertTrue(Ticket.objects.filter(vehicle=vehicle, number="SYN1").exists())
            if isinstance(response, Exception):
                self.assertEqual(vehicle.failures, 1)
            else:
                self.assertEqual(vehicle.failures, 0)
        self.assertEqual(Notification.objects.count(), 1)

    def test_nearby_stay_and_vehicle_scope(self):
        city = API + "cities/" + dc.CODE + "/"
        self.client.force_authenticate(User.objects.create_user(**PROFILE))
        cities = self.client.get(API + "cities/").json()["results"]
        self.assertEqual(
            {c["code"]: c["ticket_checks"] for c in cities}, {dc.CODE: True, CODE: True}
        )
        coords = dict(latitude=38.9, longitude=-77)
        area = self.client.post(API + "streets/nearby/", coords | {"radius_m": 100}, format="json")
        self.assertEqual(area.json()["code"], dc.CODE)
        self.assertNotIn(b"TEST-", area.content)
        key = area.json()["snapshot"]["streets"][0]["blocks"][0]["key"]
        self.assertEqual(
            self.client.post(city + "nearest/", coords, format="json").json()["key"], key
        )
        self.assertEqual(
            self.client.get(city + "blocks/", {"street": "A ST NW"}).json()["results"][0]["key"],
            key,
        )
        activity = self.client.get(
            city + "blocks/" + key + "/activity/", {"start": "2026-10-31T10:00:00Z", "hours": 1}
        )
        self.assertEqual(activity.json()["ticketed_days"], 1)
        data = dict(city=dc.CODE, plate="TEST", state="DC", confirmed=False)
        self.assertEqual(self.client.post(API + "vehicles/", data, format="json").status_code, 400)
        stay = dict(
            client_id=str(uuid.uuid4()),
            city=dc.CODE,
            block_key=key,
            consent=True,
            location_source="gps",
            start="2026-10-31T10:00:00Z",
            hours=1,
            **coords,
        )
        self.assertEqual(self.client.post(API + "parking/", stay, format="json").status_code, 201)
        self.rows[0]["attributes"]["FINE_AMOUNT"] = 65
        synchronize(dc.CODE, full=True)
        self.assertEqual(
            Stay.objects.get().block_key, Block.objects.get(city_id=dc.CODE, street="A ST NW").key
        )
        self.assertEqual(self.client.get(API + "cities/" + CODE + "/snapshot/").json(), fixture())

    def test_archive_correction_and_withdrawal(self):
        row = PublicViolation.objects.get(ticket_number="TEST-1")
        self.rows[0] = ticket(1, date(2026, 9, 30))
        self.rows.append(ticket(2, TICKET_NUMBER="extra"))
        synchronize(dc.CODE, full=True)
        self.assertEqual(self.months.call_args.args[1], date(2009, 1, 1))
        self.assertEqual(PublicViolation.objects.get(pk=row.pk).issued_on, date(2026, 9, 30))
        self.rows.pop()
        summary = synchronize(dc.CODE, full=True)
        self.assertFalse(PublicViolation.objects.get(ticket_number="extra").in_feed)
        self.assertTrue(PublicViolation.objects.get(ticket_number="older").in_feed)
        self.assertEqual(summary["history"]["retained"], 6)

    def test_invalid_release_preserves_previous_city(self):
        initial = City.objects.get(pk=dc.CODE)
        self.assertIsNone(synchronize(dc.CODE, claim="expired"))
        with patch.object(dc, "fetch_tickets", return_value=self.rows[:3]):
            with self.assertRaisesRegex(ValueError, "coverage"):
                synchronize(dc.CODE, full=True)
        with (
            patch.object(source, "months", return_value={date(2026, 9, 1): ("example", 4)}),
            patch.object(
                dc,
                "fetch_tickets",
                return_value=[ticket(i, date(2026, 9, 30)) for i in dc.QUADRANTS],
            ),
        ):
            with self.assertRaisesRegex(ValueError, "older coverage"):
                synchronize(dc.CODE, full=True)
        self.rows.append(ticket(1, date(2026, 9, 30)))
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            synchronize(dc.CODE, full=True)
        self.rows.pop()
        self.rows[0]["attributes"]["TICKET_NUMBER"] = ""
        with self.assertRaisesRegex(ValueError, "Missing"):
            synchronize(dc.CODE, full=True)
        self.rows[0] = ticket(1, FINE_AMOUNT=90)
        with patch("core.archive.merge_feed", side_effect=ValueError("failed merge")):
            with self.assertRaisesRegex(ValueError, "failed merge"):
                synchronize(dc.CODE, full=True)
        self.assertEqual(City.objects.get(pk=dc.CODE).revision, initial.revision)
        self.assertEqual(PublicViolation.objects.count(), 5)
