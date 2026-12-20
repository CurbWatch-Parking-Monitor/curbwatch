"""Synthetic public releases and authorized subscriptions. No external requests."""

import io
import json
import uuid
from datetime import date, datetime, timedelta
from unittest.mock import Mock, patch

from django.core.cache import cache
from django.test import SimpleTestCase, override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.admin import TicketParserReview
from core.archive import synchronize
from core.developer import queries
from core.models import Block, City, PublicViolation, Ticket, User, Vehicle
from core.providers import buffalo as city
from core.providers import buffalo_portal as portal
from core.providers import buffalo_source as source
from core.public_imports import buffalo_download
from core.snapshots import prepare, publish
from core.tasks import refresh

from .test_api import API, CACHE, PROFILE, fixture
from .test_buffalo_portal import TICKET, result

END = date(2026, 11, 30)
FIRST = END - 363 * source.DAY
START = END - 48 * source.DAY
VERSIONS = {source.ROADS: 1793018701, source.SUMMONSES: 1797233738}
ROAD = dict(
    nysstreetid="456",
    label="W Example St",
    completestreetname="West Example Street",
    status="Active",
    posttype="St",
    leftcitytownname="Buffalo",
    leftparity="O",
    leftfromaddress="199",
    lefttoaddress="101",
    rightcitytownname="Other",
    rightparity="E",
    rightfromaddress="100",
    righttoaddress="198",
    the_geom={
        "type": "MultiLineString",
        "coordinates": [
            [[-78.875, 42.89], [-78.873, 42.89]],
            [[-78.873, 42.89], [-78.872, 42.891]],
        ],
    },
)
DAYS = {END - i * source.DAY: (1, 0, 0) if 54 <= i <= 74 else (1, 1, 1) for i in range(364)}


def summons(day, **fields):
    row = dict(
        summno="00" + day.strftime("%Y%m%d"),
        summdt=str(day),
        viotime="12:01:00AM",
        viodesc="ALTERNATE PARKING",
        violation_street="EXAMPLE WEST",
        violation_address_number="101",
        longitude="-78.874",
        latitude="42.890",
        council_district="Example",
    )
    return {"attributes": row | fields}


def response(rows):
    data = [source.FIELDS] + [
        ",".join(row["attributes"][field] for field in source.FIELDS.split(",")) for row in rows
    ]
    stream = io.BytesIO("\n".join(data).encode())
    stream.headers = {}
    return stream


class BuffaloSource(SimpleTestCase):
    def test_wall_clock_and_repeated_slot(self):
        for clock, hour in [
            ("12:00:00AM", 0),
            ("12:59:59PM", 12),
            ("01:01:00PM", 13),
            ("13:01:00AM", None),
            ("02:60:00PM", None),
            ("", None),
        ]:
            self.assertEqual(city.issue_hour(clock), hour)
        self.assertNotEqual(
            city.category("ALTERNATE PARKING"), city.category("BUS RT. NO PARKING 1:30")
        )
        for day in [date(2026, 3, 8), date(2026, 11, 1)]:
            rows = [summons(day, summno=n, viotime="01:30:00AM") for n in ("01", "02")]
            totals = city.summarize(city.StreetIndex([ROAD]), rows, day, day)
            block = {}
            totals.apply(456, block, fines=False)
            self.assertEqual(block, dict(tickets=2, cats=[(0, 2)], slots=[(145, 1)]))

    def test_address_side_direction_parity_point_and_ties(self):
        index = city.StreetIndex([ROAD])
        row = summons(END)["attributes"]
        self.assertEqual(index.resolve(row), (456, "address_and_point"))
        self.assertEqual(len(index.blocks[456][1]["lines"]), 2)
        for fields in [
            dict(violation_street="Example East"),
            dict(violation_address_number="102"),
            dict(violation_address_number="201"),
            dict(violation_address_number="101-A"),
            dict(latitude=""),
            dict(latitude="NaN"),
            dict(longitude="-78.89"),
        ]:
            self.assertIsNone(index.resolve(row | fields)[0])
        self.assertEqual(
            city.StreetIndex([ROAD, dict(ROAD, nysstreetid="457")]).resolve(row)[1], "ambiguous"
        )
        with self.assertRaises(ValueError):
            city.StreetIndex([ROAD, ROAD])

    def test_gap_limits_map_missing_dates_rejected(self):
        self.assertEqual(source.coverage(END, DAYS), START)
        self.assertEqual(source.coverage(END, dict.fromkeys(DAYS, (1, 1, 1))), FIRST)
        for dates in [{**DAYS, END: (1, 0, 0)}, {k: v for k, v in DAYS.items() if k != FIRST}]:
            with self.assertRaises(ValueError):
                source.coverage(END, dates)

    def test_count_revision_duplicate_and_truncation_checks(self):
        for rows, revisions in [
            ([], VERSIONS),
            ([summons(START)], VERSIONS),
            ([summons(END)] * 2, VERSIONS),
            ([summons(END)], {}),
        ]:
            with (
                patch.object(source, "request", return_value=response(rows)),
                patch.object(source, "inventory", return_value={END: (1, 1, 1)}),
                patch.object(source, "revisions", return_value=revisions),
                self.assertRaises(ValueError),
            ):
                list(source.tickets(END, END, DAYS, VERSIONS))
        with (
            patch.object(source, "request", return_value=response([summons(END)])),
            patch.object(source, "inventory", return_value={END: (1, 1, 1)}),
            patch.object(source, "revisions", return_value=VERSIONS),
        ):
            self.assertEqual(list(source.tickets(END, END, DAYS, VERSIONS)), [summons(END)])
        with (
            patch.object(source, "query", side_effect=[[{"n": "2"}], [ROAD]]),
            self.assertRaises(ValueError),
        ):
            source.roads()


@override_settings(CACHES=CACHE)
class BuffaloIntegration(APITestCase):
    @classmethod
    def setUpTestData(cls):
        cls.user = User.objects.create_user(**PROFILE)
        seed = dict(fixture(), city="Buffalo, NY")
        seed["streets"][0]["blocks"].pop()
        publish(city.CODE, prepare(city.CODE, seed))

    def setUp(self):
        cache.clear()
        self.client.force_authenticate(self.user)
        self.enterContext(patch("core.public_imports.datetime")).now.return_value = datetime(
            2026, 12, 14
        )
        self.enterContext(patch.object(source, "FIRST", FIRST))
        self.inventory = self.enterContext(patch.object(source, "inventory", return_value=DAYS))
        self.enterContext(patch.object(source, "roads", return_value=[ROAD]))
        self.versions = self.enterContext(patch.object(source, "revisions", return_value=VERSIONS))
        self.rows = self.enterContext(
            patch.object(
                source,
                "tickets",
                side_effect=lambda first, end, *_: (
                    summons(day, longitude="-78.874" if DAYS[day][1] else "")
                    for day in DAYS
                    if first <= day <= end
                ),
            )
        )

    def test_archive_nearby_idempotence_and_incremental_failure(self):
        self.assertEqual(buffalo_download().ranges, [(FIRST, END)])
        summary = synchronize(city.CODE)
        current = City.objects.get()
        self.assertEqual(
            (current.weeks, current.coverage_start, current.coverage_end), (7, START, END)
        )
        self.assertEqual((summary["tickets"], summary["history"]["published"]), (49, 364))
        self.assertNotIn(b"summno", bytes(current.snapshot))
        self.assertNotIn(b"002026", bytes(current.snapshot))
        block = Block.objects.get()
        self.assertEqual(block.slots["0"], 127)
        result = self.client.post(
            API + "streets/nearby/", dict(latitude=42.890, longitude=-78.874), format="json"
        ).json()
        self.assertEqual(result["code"], city.CODE)
        self.assertEqual(result["snapshot"]["streets"][0]["blocks"][0]["key"], block.key)
        self.assertEqual(synchronize(city.CODE), summary)
        self.assertEqual(self.rows.call_count, 2)
        self.versions.return_value = VERSIONS | {source.SUMMONSES: VERSIONS[source.SUMMONSES] + 1}
        self.assertEqual(buffalo_download(current).ranges, [])
        self.assertEqual(synchronize(city.CODE)["history"]["published"], 364)
        self.assertEqual(self.rows.call_count, 2)
        self.assertEqual(Block.objects.get().key, block.key)
        self.rows.side_effect = lambda *_: (
            summons(d, longitude="" if (END - d).days < 3 else "-78.874") for d in DAYS
        )
        with self.assertRaises(ValueError):
            synchronize(city.CODE, full=True)
        self.assertEqual(PublicViolation.objects.get(issued_on=END).feature, summons(END))
        self.assertEqual(Block.objects.get().tickets, 49)
        self.assertEqual(PublicViolation.objects.count(), 364)

    def test_late_ticket_only_downloads_its_changed_issue_day(self):
        synchronize(city.CODE)
        day = END - 21 * source.DAY
        self.versions.return_value = VERSIONS | {source.SUMMONSES: VERSIONS[source.SUMMONSES] + 1}
        self.inventory.return_value = DAYS | {day: (2, 2, 2)}
        self.rows.side_effect = None
        self.rows.return_value = [summons(day), summons(day, summno="LATE")]
        self.assertEqual(synchronize(city.CODE)["history"]["published"], 365)
        self.assertEqual(self.rows.call_args.args[:2], (day, day))
        self.assertIsNone(City.objects.get().ticket_status_lookback_days)

    def test_historical_years_resume_without_publishing_partial_maps(self):
        early = date(2024, 12, 1)
        self.inventory.return_value = DAYS | {early: (1, 1, 1)}
        self.rows.side_effect = lambda first, end, *_: (
            summons(day) for day in self.inventory.return_value if first <= day <= end
        )
        claim = uuid.uuid4()
        City.objects.update(lease=claim)
        original = City.objects.get().revision
        with patch.object(source, "FIRST", date(2024, 1, 1)):
            self.assertTrue(synchronize(city.CODE, claim=str(claim))["pending"])
            self.assertEqual(PublicViolation.objects.get().issued_on, early)
            self.assertEqual(City.objects.get().revision, original)
            self.assertEqual(synchronize(city.CODE)["history"]["published"], 365)
            self.assertEqual(self.inventory.call_count, 1)
            self.assertEqual(self.rows.call_count, 2)
            self.assertNotIn("inventory", City.objects.get().archive_state)
            self.assertEqual(synchronize(city.CODE, full=True)["history"]["published"], 365)
            self.assertEqual(self.rows.call_count, 4)
            self.assertEqual(PublicViolation.objects.count(), 365)

    @patch("core.public_imports.BATCH_ROWS", 60)
    def test_recent_batches_retry_at_first_unfinished_day(self):
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim, admin_requested_at=timezone.now())
        seed = City.objects.get().revision
        self.assertTrue(synchronize(city.CODE, claim=claim, full=True)["pending"])
        saved = City.objects.get()
        self.assertEqual(PublicViolation.objects.count(), 60)
        self.assertEqual(saved.revision, seed)
        self.assertIsNotNone(saved.admin_requested_at)
        with (
            patch.object(source, "tickets", side_effect=TimeoutError),
            self.assertRaises(TimeoutError),
        ):
            synchronize(city.CODE, full=True)
        self.assertEqual(City.objects.get().archive_state, saved.archive_state)
        self.assertEqual(synchronize(city.CODE, full=True)["history"]["published"], 364)
        self.assertEqual(self.rows.call_args_list[1].args[0], FIRST + 60 * source.DAY)
        self.assertIsNone(City.objects.get().admin_requested_at)
        self.assertNotIn("buffalo_next", City.objects.get().archive_state)

    def test_repeated_summons_across_years_cannot_publish(self):
        early = date(2024, 12, 1)
        self.inventory.return_value = DAYS | {early: (1, 1, 1)}
        self.rows.side_effect = lambda first, end, *_: (
            summons(day, summno=summons(END if day == early else day)["attributes"]["summno"])
            for day in self.inventory.return_value
            if first <= day <= end
        )
        original = City.objects.get().revision
        with (
            patch.object(source, "FIRST", date(2024, 1, 1)),
            self.assertRaisesRegex(ValueError, "source inventory"),
        ):
            synchronize(city.CODE)
        self.assertEqual(City.objects.get().revision, original)
        self.assertEqual(PublicViolation.objects.get().issued_on, early)

    def test_availability_and_registration_validation(self):
        self.assertTrue(self.client.get(API + "cities/").json()["results"][0]["ticket_checks"])
        self.assertTrue(queries.cities()["results"][0]["ticket_checks"])
        data = dict(plate="00-test", state="NY", confirmed=True)
        for invalid in [
            dict(confirmed=False),
            dict(plate="UNKNOWN"),
            dict(state="XX"),
            dict(license_type="PAS"),
        ]:
            self.assertEqual(
                self.client.post(
                    API + "vehicles/", dict(data, city=city.CODE) | invalid, format="json"
                ).status_code,
                400,
            )
        result = self.client.post(
            API + "vehicles/garage/", dict(data, license_type="PAS"), format="json"
        )
        self.assertEqual(result.status_code, 200, result.content)
        self.assertEqual(result.json()[0]["city"], city.CODE)
        self.assertEqual(result.json()[0]["license_type"], "")

    @patch("core.tasks.time.sleep")
    @patch("core.tasks.queue_event")
    def test_positive_review_and_last_good_result(self, send, sleep):
        user = self.user
        vehicle = Vehicle.objects.create(user=user, city_id=city.CODE, plate="00TEST", state="PA")
        checker = Mock(return_value=[dict(TICKET, balanceDue="$12.00")])
        self.enterContext(
            patch("core.providers.ticket_diagnostics.sentry_sdk.is_initialized", return_value=True)
        )
        sdk = self.enterContext(
            patch("core.providers.ticket_diagnostics.sentry_sdk.get_client")
        ).return_value
        sdk.options = {"environment": "test"}

        def lookup(plate, state):
            response = result(checker(plate, state=state), plate=plate, state=state)
            return portal.read_results(json.dumps(response), plate, state)

        self.enterContext(patch.dict("core.tasks.CHECKERS", {city.CODE: lookup}))

        def run():
            vehicle.lease = uuid.uuid4()
            vehicle.save()
            refresh("checks", str(vehicle.pk), str(vehicle.lease))
            vehicle.refresh_from_db()

        run()
        checker.assert_called_once_with("00TEST", state="PA")
        send.assert_not_called()
        # The same registration can return tickets on every scheduled check.
        run()
        self.assertEqual(sdk.capture_event.call_count, 1)
        first = vehicle.last_success
        checker.return_value = [{"unknownField": "Unverified"}]
        run()
        self.assertEqual(vehicle.last_success, first)
        self.assertEqual(vehicle.failures, 1)
        self.assertEqual(Ticket.objects.get().details["balance_cents"], 1200)
        admin = Mock(user=Mock())
        signals = [c.args[0]["tags"]["signal"] for c in sdk.capture_event.call_args_list]
        self.assertEqual(signals, ["BUFFALO_TICKET_PARSE_SUCCESS", "BUFFALO_TICKET_PARSE_FAILED"])
        for capture in sdk.capture_event.call_args_list:
            self.assertEqual(capture.args[0]["level"], "error")
        for private in ["00TEST", str(vehicle.pk), "Unverified", "Example"]:
            self.assertNotIn(private, str(sdk.capture_event.call_args_list))
        for signal in signals:
            review = TicketParserReview(admin, {"parser_review": [signal]}, Vehicle, Mock())
            self.assertEqual(review.queryset(admin, Vehicle.objects.all()).get(), vehicle)
        vehicle.confirmed_at = timezone.now() + timedelta(seconds=2)
        vehicle.save()
        self.assertFalse(review.queryset(admin, Vehicle.objects.all()).exists())
        checker.return_value = [dict(TICKET, balanceDue="$35.00")]
        run()
        self.assertEqual(send.call_args.args[1], "ticket_status")
        checker.return_value = []
        run()
        self.assertEqual(Ticket.objects.get().details["balance_cents"], 3500)
