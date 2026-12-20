import json
import uuid
from datetime import date, timedelta
from io import StringIO
from unittest.mock import patch

from django.core.management import call_command
from django.db import connection
from django.test import TestCase, override_settings

from core.archive import merge_feed, synchronize
from core.leaderboards import missing_months, publish_leaderboards
from core.models import City, Ticket, User, Vehicle
from core.providers import new_york_city as nyc
from core.providers import syracuse
from core.providers import washington_dc as dc
from core.snapshots import prepare, publish

from .test_api import CACHE, CODE, PROFILE, fixture
from .test_archive import feature, mock_feed, records
from .test_dc import ticket
from .test_nyc import ISSUE

END = date(2026, 2, 1)


def board(ranking, period="week", code=CODE, limit=10):
    stream = StringIO()
    call_command("leaderboard", code, ranking, period=period, limit=limit, stdout=stream)
    return json.loads(stream.getvalue())


def results(*args, **kwargs):
    return [
        (r["rank"], r["kind"], r["label"], r["tickets"]) for r in board(*args, **kwargs)["results"]
    ]


def source(number, offset, badge=None, officer=None, location="101 Example St"):
    row = feature(number, str(END - timedelta(days=offset)), "Paid", location)
    row["attributes"].update(badge_number=badge, officer_id=officer)
    return row


def city_snapshot(code, name, streets):
    data = fixture() | {"city": name}
    blocks = data["streets"][0]["blocks"]
    data["streets"] = [dict(name=label, blocks=blocks) for label in streets]
    data["streets"].append(dict(name="Never observed", blocks=blocks[1:]))
    publish(code, prepare(code, data))
    return City.objects.get(pk=code)


class Leaderboards(TestCase):
    def signed_week(self):
        from rest_framework.test import APIClient

        client = APIClient()
        client.force_authenticate(User.objects.create(email="driver@example.invalid"))
        return client.get("/api/v1/streets/leaderboards/")

    def setUp(self):
        self.city = city_snapshot(CODE, "Syracuse, NY", ["Example St", "E Water St", "Quiet Ave"])

    def load(self, rows, ranges=None):
        merge_feed(self.city, syracuse, map(json.dumps, rows), ranges=ranges)
        publish_leaderboards(CODE, syracuse)

    def test_inclusive_windows_identifiers_and_city_isolation(self):
        rows = [source(i, i, "007", "unused") for i in (0, 6, 7, 29, 30)]
        rows += [source(101, 0, officer="007"), source(102, 0), source(103, -1, "009")]
        rows += [feature(104, None, "Issued")]
        user = User.objects.create_user(**PROFILE)
        v = Vehicle.objects.create(user=user, city_id=CODE, state="NY", plate="PRIVATE1")
        Ticket.objects.create(vehicle=v, number="S1", details={}, badge_number="999")
        self.load(rows)
        self.assertEqual(
            results("issuers", "day"), [(1, "badge", "007", 1), (1, "officer", "007", 1)]
        )
        self.assertEqual(results("issuers", limit=1), [(1, "badge", "007", 2)])
        self.assertEqual(results("issuers", "month")[0], (1, "badge", "007", 4))
        self.assertEqual(results("issuers", "all")[0], (1, "badge", "007", 5))
        self.assertEqual(board("issuers", "month")["starts_on"], "2026-01-03")
        self.assertEqual(board("issuers")["ends_on"], str(END))
        self.assertEqual(results("issuers", code=dc.CODE), [])
        self.assertEqual(results("most-ticketed", "all"), [(1, "street", "Example St", 8)])

    def test_eligible_zeroes_aliases_unknowns_and_ties(self):
        self.load(
            [
                source(1, 0),
                source(2, 0, location="222 Example Street"),
                source(3, 1, location="123 Water Street East"),
                source(4, 0, location="Unknown lot"),
                source(5, 0, location=None),
            ]
        )
        self.assertEqual(
            results("most-ticketed"),
            [
                (1, "street", "Example St", 2),
                (2, "street", "E Water St", 1),
                (3, "street", "Quiet Ave", 0),
            ],
        )
        self.assertEqual(
            results("least-ticketed", "day", limit=2),
            [(1, "street", "E Water St", 0), (1, "street", "Quiet Ave", 0)],
        )
        self.assertEqual(results("issuers"), [])
        self.load([source(1, 10)])
        self.assertEqual(results("least-ticketed"), [])

    @override_settings(CACHES=CACHE)
    def test_signed_in_week_has_dates_ties_and_no_issuer_or_account_data(self):
        city_snapshot(dc.CODE, "Washington, DC", ["Main St NW"])
        self.load([source(1, 0, "SECRET"), source(2, 6), source(3, 7)])
        self.assertEqual(self.client.get("/api/v1/streets/leaderboards/").status_code, 401)
        response = self.signed_week()
        self.assertEqual(response.status_code, 200)
        self.assertNotIn(b"SECRET", response.content)
        by_city = {row["code"]: row for row in response.json()}
        city = by_city[CODE]
        self.assertEqual(city["starts_on"], "2026-01-26")
        self.assertEqual(city["ends_on"], "2026-02-01")
        self.assertEqual(city["most"][0], dict(street="Example St", tickets=2, tied_streets=1))
        self.assertEqual(city["fewest"][0], dict(street="E Water St", tickets=0, tied_streets=2))
        self.assertEqual(
            city["facts"], [dict(kind="meter", tickets=2, street="Example St", street_tickets=2)]
        )
        self.assertEqual(by_city[dc.CODE]["facts"], [])
        self.assertEqual(by_city[dc.CODE]["most"], [])
        self.assertIsNone(by_city[dc.CODE]["ends_on"])

    def test_weekly_facts_include_unmapped_tickets_and_follow_corrections(self):
        # The city total includes unmapped locations. The highlighted street
        # includes only its own matched tickets from the same seven days.
        restricted = [
            source(1, 0),
            source(2, 6),
            source(3, 7),
            source(4, 0, location="100 E Water St"),
            source(5, 0, location="Unknown lot"),
        ]
        for row in restricted:
            row["attributes"]["description"] = "NO PARKING"
        self.load([*restricted, source(6, 1)])
        self.city.refresh_from_db()
        self.assertEqual(
            self.city.weekly_street_facts,
            [
                dict(kind="restricted", tickets=4, street="Example St", street_tickets=2),
                dict(kind="meter", tickets=1, street="Example St", street_tickets=1),
            ],
        )
        self.load([source(1, 0, location="100 E Water St")], [(END, END)])
        self.city.refresh_from_db()
        self.assertEqual(
            self.city.weekly_street_facts,
            [
                dict(kind="restricted", tickets=1, street="Example St", street_tickets=1),
                dict(kind="meter", tickets=2, street="E Water St", street_tickets=1),
            ],
        )

    @override_settings(CACHES=CACHE)
    def test_signed_in_week_limits_even_large_ties(self):
        city_snapshot(CODE, "Syracuse, NY", ["Example St"] + [f"Quiet {s} Ave" for s in "ABCDE"])
        self.load([source(1, 0)])
        city = self.signed_week().json()[0]
        self.assertEqual(len(city["most"]), 3)
        self.assertEqual(len(city["fewest"]), 3)
        self.assertEqual(city["fewest"][0]["tied_streets"], 5)

    def test_moved_corrected_and_withdrawn_replays(self):
        self.load([source(1, 1, "A1"), source(2, 0, "B1"), source(3, 2, "A1")])
        replacement = [source(1, 0, "C1", location="100 E Water St")]
        for _ in range(2):
            self.load(replacement, [(END, END)])
            self.assertEqual(
                results("issuers", "all"), [(1, "badge", "A1", 1), (1, "badge", "C1", 1)]
            )
            self.assertEqual(
                results("most-ticketed", "all"),
                [(1, "street", "E Water St", 1), (1, "street", "Example St", 1)],
            )
        self.load([], [(END, END)])
        self.assertEqual(results("issuers", "all"), [(1, "badge", "A1", 1)])
        self.assertEqual(results("issuers", "day"), [])
        self.load([source(1, 0)], [(END, END)])
        self.assertEqual(results("issuers", "day"), [(1, "badge", "C1", 1)])

    def test_nyc_no_parking_excludes_cleaning_and_no_standing(self):
        city = city_snapshot(nyc.CODE, "New York City, NY", ["71 ROAD · Queens"])
        rows = [
            (str(i), str(END), code, *ISSUE[3:])
            for i, code in enumerate(["20", "20", "21", "14", "46", "40"], start=1)
        ]
        merge_feed(city, nyc, map(json.dumps, rows))
        publish_leaderboards(nyc.CODE, nyc)
        city.refresh_from_db()
        self.assertEqual(
            [(fact["kind"], fact["tickets"]) for fact in city.weekly_street_facts],
            [("no_parking", 2), ("double_parking", 1), ("sweeping", 1)],
        )

    def test_borough_and_quadrant_are_part_of_street_identity(self):
        city = city_snapshot(
            nyc.CODE, "New York City, NY", ["71 ROAD · Queens", "71 ROAD · Brooklyn"]
        )
        rows = [
            (ISSUE[0], str(END), ISSUE[2], "Q", *ISSUE[4:], "00042"),
            ("110", str(END), ISSUE[2], "K", *ISSUE[4:], "00042"),
        ]
        merge_feed(city, nyc, map(json.dumps, rows))
        publish_leaderboards(nyc.CODE, nyc)
        self.assertEqual(
            results("most-ticketed", code=nyc.CODE),
            [(1, "street", "71 ROAD · Brooklyn", 1), (1, "street", "71 ROAD · Queens", 1)],
        )
        city.refresh_from_db()
        self.assertEqual(
            city.weekly_street_facts,
            [dict(kind="sweeping", tickets=2, street="71 ROAD · Brooklyn", street_tickets=1)],
        )
        self.assertEqual(results("issuers", code=nyc.CODE), [(1, "officer", "00042", 2)])
        city = city_snapshot(dc.CODE, "Washington, DC", ["A ST NW", "A ST NE"])
        merge_feed(city, dc, map(json.dumps, [ticket(1, END), ticket(2, END)]))
        publish_leaderboards(dc.CODE, dc)
        self.assertEqual(
            results("most-ticketed", code=dc.CODE),
            [(1, "street", "A ST NE", 1), (1, "street", "A ST NW", 1)],
        )
        self.assertEqual(results("issuers", code=dc.CODE), [])
        city.refresh_from_db()
        self.assertEqual(
            city.weekly_street_facts,
            [dict(kind="sweeping", tickets=2, street="A ST NE", street_tickets=1)],
        )

    def test_existing_archive_resumes_one_month_per_claim_without_download(self):
        with mock_feed():
            synchronize(CODE)
        expected = results("most-ticketed", "all")
        self.assertTrue(expected)
        with connection.cursor() as cursor:
            cursor.execute(
                "TRUNCATE core_ticket_daily, core_ticket_totals, core_ticket_leaderboard"
            )
        self.city.refresh_from_db()
        missing = missing_months(self.city)
        self.assertGreater(len(missing), 1)
        with patch("core.archive.syracuse_download") as download:
            for n in range(len(missing)):
                self.assertEqual(results("most-ticketed", "all"), [])
                claim = uuid.uuid4()
                City.objects.update(lease=claim)
                self.assertTrue(synchronize(CODE, claim=str(claim))["pending"])
                self.assertEqual(len(missing_months(self.city)), len(missing) - n - 1)
            download.assert_not_called()
        self.assertEqual(results("most-ticketed", "all"), expected)

    def test_bad_import_leaves_daily_and_published_totals_intact(self):
        with mock_feed():
            synchronize(CODE)
        before = results("most-ticketed", "all")
        with mock_feed(records()[:1]), self.assertRaises(ValueError):
            synchronize(CODE, full=True)
        self.assertEqual(results("most-ticketed", "all"), before)
        self.city.refresh_from_db()
        self.assertFalse(missing_months(self.city))
        publish_leaderboards(CODE, syracuse)
        self.assertEqual(results("most-ticketed", "all"), before)
