"""County releases and private eTIMS lookups, entirely synthetic."""

import uuid
from datetime import date, timedelta
from unittest.mock import Mock, patch
from urllib.parse import parse_qs

import httpx
from django.core.cache import cache
from django.test import SimpleTestCase, override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.activity import activity
from core.archive import synchronize
from core.developer import queries
from core.models import Block, City, Delivery, Notification, PublicViolation, Ticket, User, Vehicle
from core.providers import montgomery as city
from core.providers import montgomery_portal as portal
from core.providers import montgomery_source as source
from core.snapshots import prepare, publish
from core.tasks import refresh

from .test_api import API, CACHE, PROFILE
from .test_dc_portal import results

START, END = date(2024, 7, 1), date(2025, 6, 30)
VERSIONS = dict.fromkeys((source.TICKETS, source.DISTRICTS, source.ROADS), 1752500000)
ROAD = dict(
    istreet="EXAMPLE ST",
    l_f_add="189",
    l_t_add="101",
    the_geom=dict(type="MultiLineString", coordinates=[[[-77.098, 38.988], [-77.096, 38.988]]]),
)
DISTRICT = dict(
    type="Polygon",
    coordinates=[
        [[-77.10, 38.98], [-77.09, 38.98], [-77.09, 38.99], [-77.10, 38.99], [-77.10, 38.98]]
    ],
)


def ticket(d=START, **kwargs):
    return (
        dict(
            ticket_number=d.strftime("%Y%m%d"),
            date_time=f"{d}T01:35:00.000",
            parking_division="02",
            ticket_location="101 EXAMPLE ST",
            violation_code="050",
            violation_description="METER",
            plate="PRIVATE",
        )
        | kwargs
    )


def form(plate="", message=""):
    error = f'<li class="error">{message}</li>' if message else ""
    return f'''<form name="inputForm" action="{portal.SUBMIT}">
    <input name="clientcode" value="73"><input name="clientAccount" value="7">
    <input name="requestType" value="submit"><input name="requestCount" value="1">
    <input name="ticketNumber" value=""><input name="plateNumber" value="{plate}">
    <select name="statePlate"><option value="MD" selected>Maryland</option>
    <option value="VA">Virginia</option></select>{error}</form>'''


def county_results(size):
    rows = "".join(
        f"<tr><td>{100000000 + i}</td><td>10/11/2025</td><td>Meter</td>"
        "<td>Example St</td><td>$1.00</td></tr>"
        '<tr><td><input name="ticketTotalPayment" value="1.00"></td></tr>'
        for i in range(size)
    )
    return f"""<form name="selectForm" action="/pbw/selectAction.doh">
        Inquiring Document: Plate VADEMO123
        <table><tr><th>Ticket Number</th><th>Issue Date</th><th>Violation</th>
        <th>Location</th><th>Amount</th></tr>{rows}</table>
        <input name="allTotalPayment" value="{size:,}.00"></form>"""


class CountySource(SimpleTestCase):
    def test_complete_stable_release(self):
        days = {START + timedelta(days=i): 1 for i in range(365)}
        self.assertEqual(source.coverage(days), (START, END))
        for partial in (dict(list(days.items())[:345]), days | {END + timedelta(days=1): 1}):
            with self.assertRaises(ValueError):
                source.coverage(partial)
        with (
            patch.object(source, "query") as query,
            patch.object(source, "inventory", return_value=days),
            patch.object(source, "revisions", return_value=VERSIONS) as versions,
        ):
            query.return_value = [ticket(day) for day in days]
            self.assertEqual(len(list(source.tickets(days, VERSIONS))), 365)
            versions.return_value = {}
            with self.assertRaisesRegex(ValueError, "changing"):
                list(source.tickets(days, VERSIONS))
            for bad in ([ticket()] * 365, [ticket()]):
                query.return_value = bad
                with self.assertRaises(ValueError):
                    list(source.tickets(days, VERSIONS))

    def test_excludes_garages_lots_and_ambiguous_addresses(self):
        index = city.StreetIndex([ROAD], DISTRICT)
        for change, reason in [
            (dict(parking_division="03"), "other_division"),
            (dict(ticket_location="G49 A"), "garage"),
            (dict(ticket_location="L05"), "lot"),
            (dict(violation_code="036"), "off_street"),
            (dict(ticket_location="199 EXAMPLE ST"), "outside_range"),
            (dict(ticket_location="124 EXAMPLE AVE"), "unmatched"),
        ]:
            self.assertEqual(index.resolve(ticket(**change)), (None, reason))
        snapshot, _ = city.build(index, index.features([ticket()]), START, END, VERSIONS)
        b = snapshot["streets"][0]["blocks"][0]
        self.assertEqual(b["weekdays"], [1, 0, 0, 0, 0, 0, 0])
        for change in (dict(weekdays=[0] * 7), dict(weekdays=[1]), dict(slots=[])):
            snapshot["streets"][0]["blocks"][0] = b | change
            with self.assertRaises(ValueError):
                prepare(city.CODE, snapshot)
        snapshot["streets"][0]["blocks"][0] = b
        with self.assertRaises(ValueError):
            prepare(city.CODE, snapshot | dict(weeks=52))


@override_settings(CACHES=CACHE)
class CountyIntegration(APITestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        self.client.force_authenticate(User.objects.create_user(**PROFILE))
        index = city.StreetIndex([ROAD], DISTRICT)
        seed, _ = city.build(index, index.features([ticket()]), START, END, VERSIONS)
        publish(city.CODE, prepare(city.CODE, seed))
        self.enterContext(patch.object(source, "roads", return_value=([ROAD], DISTRICT)))
        self.enterContext(patch.object(source, "revisions", return_value=VERSIONS))
        self.days = self.enterContext(
            patch.object(
                source, "inventory", return_value={START + timedelta(days=i): 1 for i in range(365)}
            )
        )
        self.rows = self.enterContext(
            patch.object(
                source,
                "tickets",
                side_effect=lambda days, _: [
                    ticket(d, parking_division="3" if d == END else "2") for d in days
                ],
            )
        )

    def test_changed_issue_dates_only_including_a_withdrawal(self):
        synchronize(city.CODE)
        self.rows.reset_mock()
        late = START + timedelta(days=10)
        self.days.return_value[late] = 2
        del self.days.return_value[END]
        self.rows.side_effect = lambda days, _: [ticket(late), ticket(late, ticket_number="LATE")]
        with patch.object(
            source,
            "revisions",
            return_value=VERSIONS | {source.TICKETS: VERSIONS[source.TICKETS] + 1},
        ):
            synchronize(city.CODE)
        self.assertEqual(self.rows.call_count, 1)
        self.assertEqual(self.rows.call_args.args[0], {late: 2})
        self.assertTrue(PublicViolation.objects.get(ticket_number="LATE").in_feed)
        self.assertFalse(PublicViolation.objects.get(issued_on=END).in_feed)

    def test_import_publication_replay_rollback_and_rollover(self):
        summary = synchronize(city.CODE)
        self.assertEqual(summary["history"]["published"], 365)
        self.assertEqual(summary["tickets"], 364)
        self.assertNotIn("plate", PublicViolation.objects.first().feature["attributes"])
        self.assertNotIn(b"ticket_number", bytes(City.objects.get().snapshot))
        result = self.client.post(
            API + "streets/nearby/", dict(latitude=38.988, longitude=-77.097), format="json"
        ).json()
        snap = result["snapshot"]
        self.assertEqual((snap["version"], snap["weeks"]), (2, 0))
        b = snap["streets"][0]["blocks"][0]
        self.assertNotIn("slots", b)
        self.assertEqual(b["weekdays"], [52] * 7)
        self.assertIsNone(activity(Block.objects.get(), timezone.now())["chance"])
        self.assertEqual(synchronize(city.CODE), summary)
        self.assertEqual(self.rows.call_count, 1)
        self.assertEqual(synchronize(city.CODE, full=True)["tickets"], 364)
        self.assertEqual(PublicViolation.objects.count(), 365)
        self.rows.side_effect = lambda days, _: [ticket(d, parking_division="4") for d in days]
        with self.assertRaisesRegex(ValueError, "placement"):
            synchronize(city.CODE, full=True)
        self.assertEqual(Block.objects.get().tickets, 364)
        self.assertEqual(
            PublicViolation.objects.get(issued_on=START).feature["placement"], "mapped"
        )
        self.days.return_value = {END + timedelta(days=i + 1): 1 for i in range(365)}
        self.rows.side_effect = lambda days, _: [ticket(d) for d in days]
        summary = synchronize(city.CODE, full=True)
        self.assertEqual(summary["tickets"], 365)
        self.assertEqual(PublicViolation.objects.filter(in_feed=True).count(), 730)

    @patch("core.public_imports.BATCH_ROWS", 100)
    def test_county_partial_year_retries_and_publishes_only_at_end(self):
        claim = str(uuid.uuid4())
        City.objects.update(lease=claim)
        revision = City.objects.get().revision
        self.assertTrue(synchronize(city.CODE, claim=claim, full=True)["pending"])
        self.assertEqual(PublicViolation.objects.count(), 100)
        self.assertEqual(City.objects.get().revision, revision)
        with (
            patch.object(source, "tickets", side_effect=TimeoutError),
            self.assertRaises(TimeoutError),
        ):
            synchronize(city.CODE, full=True)
        self.assertEqual(synchronize(city.CODE, full=True)["tickets"], 364)
        self.assertEqual(min(self.rows.call_args_list[1].args[0]), START + timedelta(days=100))
        self.assertEqual(self.rows.call_count, 4)
        self.assertNotIn("county_next", City.objects.get().archive_state)

    def test_missing_archive_rows_and_reused_numbers_roll_back(self):
        synchronize(city.CODE)
        self.rows.side_effect = lambda days, _: [ticket(d) for d in days if d != END]
        with self.assertRaisesRegex(ValueError, "archive count"):
            synchronize(city.CODE, full=True)
        self.assertEqual(PublicViolation.objects.filter(in_feed=True).count(), 365)
        # A legitimate correction changes the daily inventory.
        del self.days.return_value[END]
        synchronize(city.CODE, full=True)
        self.assertFalse(PublicViolation.objects.get(issued_on=END).in_feed)
        self.days.return_value = {END + timedelta(days=i + 1): 1 for i in range(365)}
        self.rows.side_effect = lambda days, _: [
            ticket(d, ticket_number=START.strftime("%Y%m%d")) if d == min(days) else ticket(d)
            for d in days
        ]
        with self.assertRaisesRegex(ValueError, "reused across fiscal years"):
            synchronize(city.CODE, full=True)
        self.assertTrue(PublicViolation.objects.filter(issued_on=START, in_feed=True).exists())
        self.assertEqual(City.objects.get().coverage_end, END)

    @patch("core.tasks.time.sleep")
    def test_large_monitored_result_through_worker_and_all_account_pages(self, sleep):
        response = self.client.post(
            API + "vehicles/garage/",
            dict(plate="DEMO123", state="VA", confirmed=True),
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        vehicle = Vehicle.objects.get()
        calls = []
        html = county_results(1001)

        def respond(request):
            calls.append((request.method, request.url.path))
            if request.method == "GET":
                return httpx.Response(200, text=form())
            self.assertEqual(request.url.path, portal.SUBMIT)
            self.assertEqual(parse_qs(request.content.decode())["statePlate"], ["VA"])
            return httpx.Response(200, text=html)

        def run():
            vehicle.lease = uuid.uuid4()
            vehicle.save(update_fields=["lease"])
            client = httpx.Client(base_url=portal.BASE, transport=httpx.MockTransport(respond))
            with patch.object(portal.httpx, "Client", return_value=client):
                refresh("checks", str(vehicle.pk), str(vehicle.lease))
            vehicle.refresh_from_db()

        run()
        self.assertEqual(calls, [("GET", portal.INPUT), ("POST", portal.SUBMIT)])
        self.assertIsNotNone(vehicle.last_success)
        self.assertEqual(Ticket.objects.filter(vehicle=vehicle).count(), 1001)
        self.assertEqual(Notification.objects.count(), 1001)
        self.assertFalse(Delivery.objects.exists())
        run()
        self.assertEqual(Notification.objects.count(), 1001)
        last = vehicle.last_success
        html = county_results(50).replace("<table>", "Showing 1–50 of 1,001<table>")
        run()
        self.assertEqual(vehicle.last_success, last)
        self.assertEqual(vehicle.failures, 1)
        seen = set()
        page = 1
        while True:
            data = self.client.get(API + "tickets/", dict(vehicle=vehicle.pk, page=page)).json()
            self.assertEqual(data["count"], 1001)
            for item in data["results"]:
                self.assertEqual(item["vehicle"], str(vehicle.pk))
                self.assertEqual(item["details"]["balance_cents"], 100)
                seen.add(item["number"])
            if not data["next"]:
                break
            page += 1
        self.assertEqual(page, 21)
        self.assertEqual(seen, {str(100000000 + i) for i in range(1001)})
        self.client.force_authenticate(
            User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))
        )
        self.assertEqual(
            self.client.get(API + "tickets/", dict(vehicle=vehicle.pk)).json()["count"], 0
        )

    def test_explicit_opt_in(self):
        url = API + "vehicles/garage/"
        data = dict(plate="Demo-123", state="VA", confirmed=True)
        for invalid in (dict(confirmed=False), dict(state="PR"), dict(plate="UNKNOWN")):
            self.assertEqual(self.client.post(url, data | invalid, format="json").status_code, 400)
        self.assertFalse(Vehicle.objects.exists())
        response = self.client.post(url, data, format="json")
        self.assertEqual(response.status_code, 200, response.content)
        vehicle = Vehicle.objects.get()
        self.assertEqual(vehicle.city_id, city.CODE)
        vehicle.last_success = timezone.now()
        access = Mock()
        access.vehicle.return_value = vehicle
        summary = queries.summary(access, Mock(id=vehicle.pk))
        self.assertFalse(summary["stale"])
        self.assertFalse(summary["complete"])


@override_settings(CACHES=CACHE)
class CountyLookup(SimpleTestCase):
    def test_only_posts_the_search_form_and_accepts_explicit_zero_after_state_reset(self):
        calls = []

        def respond(request):
            calls.append((request.method, request.url.path))
            if request.method == "GET":
                return httpx.Response(200, text=form())
            self.assertEqual(
                parse_qs(request.content.decode()),
                dict(
                    clientcode=["73"],
                    clientAccount=["7"],
                    requestType=["submit"],
                    requestCount=["1"],
                    statePlate=["VA"],
                    plateNumber=["DEMO123"],
                    submit=["Submit"],
                ),
            )
            return httpx.Response(
                200, text=form("DEMO123", "The Plate entered has a balance of $0.00.")
            )

        client = httpx.Client(base_url=portal.BASE, transport=httpx.MockTransport(respond))
        with patch.object(portal.httpx, "Client", return_value=client):
            self.assertEqual(portal.check("DEMO123", "VA"), [])
        self.assertEqual(calls, [("GET", portal.INPUT), ("POST", portal.SUBMIT)])

    def test_no_plate_match_with_county_state_reset(self):
        html = form("DEMO123", "Plate is not found")
        self.assertEqual(portal.tickets(portal.Page(html), "DEMO123", "VA"), [])
        for bad in (
            html.replace("DEMO123", "OTHER"),
            html.replace("Plate is not found", "Plate number is too long"),
            html.replace('value="MD"', 'value="NY"'),
            html.replace('value="73"', 'value="09"'),
            html.replace('value="VA"', 'value="CA"'),
            html + results(),
        ):
            with self.subTest(html=bad), self.assertRaises(portal.PortalError):
                portal.tickets(portal.Page(bad), "DEMO123", "VA")

    def test_unverified_response_is_never_empty(self):
        zero = form("DEMO123", "The Plate entered has a balance of $0.00.")
        for html in (
            form(),
            zero.replace("DEMO123", "OTHER"),
            zero.replace("0.00", "2.00"),
            zero + results(),
            county_results(2).replace("<table>", "Page 1 of 2<table>"),
            county_results(2) + "<footer>Showing 1 to 2 of 12</footer>",
            county_results(2) + '<a href="?page=2" rel="next">Next</a>',
            county_results(2).replace("100000001", "100000000"),
            results(),
            results().replace("MDDEMO123", "VADEMO123").replace('value="225.50"', 'value="0.00"'),
        ):
            with self.assertRaises(portal.PortalError):
                portal.tickets(portal.Page(html), "DEMO123", "VA")
        rows = portal.tickets(portal.Page(results()), "DEMO123", "MD")
        self.assertEqual([r["balance_cents"] for r in rows], [20000, 2550])
        self.assertEqual(rows[0]["status"], "Unknown")
