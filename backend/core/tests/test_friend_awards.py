"""Competition results always follow the current audience, observations and consent."""

from datetime import UTC, date, datetime
from unittest.mock import patch
from uuid import uuid4

from django.core.cache import cache
from django.test import override_settings
from rest_framework.test import APIClient, APITestCase

from core.friends import awards
from core.friends.coverage import MonitoringSpan
from core.friends.models import FriendSelection, Friendship
from core.models import City, Ticket, Vehicle
from core.providers.new_york_city import CODE as NYC

from .test_friends import ROOT, SETTINGS, WEB, account, client_for

BEGIN = datetime(2023, 1, 1, 12, tzinfo=UTC)
NOW = datetime(2025, 6, 20, 12, tzinfo=UTC)
BOARDS = [
    "biggest_taxpayer",
    "most_paid",
    "most_wanted",
    "law_abiding_citizen",
    "high_roller",
    "repeat_offender",
    "most_improved",
]
METRICS = ["counts", "fines", "payments", "categories", "streaks"]


def enroll(owner, code=NYC):
    city, _ = City.objects.get_or_create(
        code=code,
        defaults=dict(
            name="Private City",
            timezone="America/New_York",
            state="NY",
            coverage_start=BEGIN.date(),
            coverage_end=NOW.date(),
            generated_at=NOW,
            snapshot=b"",
            weeks=52,
            summary={},
        ),
    )
    vehicle = Vehicle.objects.create(
        user=owner, city=city, plate="HIDDEN", state="NY", last_success=NOW
    )
    selection, _ = FriendSelection.objects.get_or_create(user=owner)
    selection.vehicles.add(vehicle)
    MonitoringSpan.objects.create(vehicle=vehicle, started_at=BEGIN, through=NOW)
    return vehicle


def ticket(vehicle, day, fine=1050, paid=50, category="EXPIRED METER"):
    return Ticket.objects.create(
        vehicle=vehicle,
        number="SECRET-" + str(uuid4()),
        details=dict(issue_day=day, description=category, fine_cents=fine, paid_cents=paid),
    )


@override_settings(**SETTINGS)
class FriendAwardsTests(APITestCase):
    @classmethod
    def setUpTestData(cls):
        cls.tony, cls.jake, cls.adele = map(account, ["tony", "jacob", "adele"])
        cls.a_car, cls.b_car, cls.c_car = map(enroll, [cls.tony, cls.jake, cls.adele])
        cls.ab = Friendship.objects.create(
            sender_id=cls.tony.pk, recipient_id=cls.jake.pk, accepted_at=BEGIN
        )
        cls.ac = Friendship.objects.create(
            sender_id=cls.adele.pk, recipient_id=cls.tony.pk, accepted_at=BEGIN
        )

    def setUp(self):
        cache.clear()
        self.a, self.b, self.c = map(client_for, [self.tony, self.jake, self.adele])
        self.today = self.enterContext(patch.object(awards, "today", return_value=NOW.date()))

    def share(self, client, link, metrics=METRICS, boards=BOARDS, history=True, extra=()):
        response = client.put(
            f"{ROOT}{link.pk}/sharing/",
            dict(metrics=metrics, boards=boards, history=history, extra_badges=extra),
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.content)

    def results(self, board="most_wanted", period="month", viewer=None):
        response = (viewer or self.a).get(ROOT + "leaderboard/", {"board": board, "period": period})
        self.assertEqual(response.status_code, 200, response.content)
        self.assertEqual(response["Cache-Control"], "private, no-store")
        page = response.json()
        self.assertEqual(page["board"], board)
        self.assertEqual(page["count"], len(page["results"]))
        for marker in ("PRIVATE", "SECRET-", "HIDDEN", "@example.invalid", "Private City"):
            self.assertNotContains(response, marker)
        for row in page["results"]:
            self.assertEqual(set(row), {"rank", "value", "handle", "friendship_id"})
        return [(r["handle"], r["rank"], r["value"]) for r in page["results"]]

    def test_all_time_uses_reliable_coverage_even_with_historical_tickets(self):
        ticket(self.a_car, "2021-12-03")
        ticket(self.a_car, "2024-04-07")
        self.assertEqual(self.results(period="all"), [("tony", 1, 1)])
        response = self.a.get(ROOT + "leaderboard/?period=all")
        self.assertEqual(response.json()["start"], BEGIN.date().isoformat())

    def test_every_board_uses_its_metric_and_competition_ranks(self):
        self.share(self.b, self.ab)
        self.share(self.c, self.ac)
        ticket(self.a_car, "2025-06-01")
        ticket(self.a_car, "2025-06-10", category="FIRE HYDRANT ON PRIVATE ROAD")
        ticket(self.b_car, "2025-06-02", 2500, 0)
        ticket(self.b_car, "2025-06-05", 2500, 3000)
        ticket(self.c_car, "2025-06-18", 8000, 0)
        for day in [1, 2, 11, 12, 18, 25]:
            ticket(self.a_car, f"2024-06-{day:02d}")
        ticket(self.b_car, "2024-06-11")
        expected = {
            "biggest_taxpayer": [("adele", 1, 8000), ("jacob", 2, 5000), ("tony", 3, 2100)],
            "most_paid": [("jacob", 1, 3000), ("tony", 2, 100), ("adele", 3, 0)],
            "most_wanted": [("jacob", 1, 2), ("tony", 1, 2), ("adele", 3, 1)],
            "law_abiding_citizen": [("adele", 1, 17), ("jacob", 2, 15), ("tony", 3, 10)],
            "high_roller": [("adele", 1, 8000), ("jacob", 2, 2500), ("tony", 3, 1050)],
            "repeat_offender": [("jacob", 1, 2), ("adele", 2, 1), ("tony", 2, 1)],
            "most_improved": [("tony", 1, 3), ("adele", 2, -1), ("jacob", 2, -1)],
        }
        for board, rows in expected.items():
            with self.subTest(board=board):
                self.assertEqual(self.results(board), rows)
        ticket(self.a_car, "2025-01-01")
        self.assertEqual(self.results(period="year")[0], ("tony", 1, 3))
        self.assertEqual(self.results(period="all")[0], ("tony", 1, 9))
        self.assertEqual(self.results("most_improved", "year")[0], ("tony", 1, 2))
        self.assertEqual(self.results(viewer=self.b), [("jacob", 1, 2)])

    def test_incomplete_metrics_independent_eligibility_and_removal(self):
        self.share(self.b, self.ab)
        self.share(self.c, self.ac)
        ticket(self.b_car, "2025-06-08", fine=None, paid=200)
        ticket(self.c_car, "2025-06-09", fine=5000, paid=None)
        ticket(self.a_car, "2025-06-10", fine=1100, paid=300)
        self.assertEqual(self.results("most_paid"), [("tony", 1, 300), ("jacob", 2, 200)])
        self.assertEqual(self.results("biggest_taxpayer"), [("adele", 1, 5000), ("tony", 2, 1100)])
        self.assertEqual(len(self.results()), 3)
        MonitoringSpan.objects.filter(vehicle=self.c_car).update(
            started_at=datetime(2025, 5, 19, 16, tzinfo=UTC)
        )
        self.assertEqual(len(self.results()), 3)
        self.assertEqual(len(self.results("most_improved")), 2)
        MonitoringSpan.objects.filter(vehicle=self.c_car).delete()
        self.assertEqual(len(self.results()), 2)
        self.assertEqual(self.b.delete(f"{ROOT}{self.ab.pk}/").status_code, 204)
        self.assertEqual(self.results(), [("tony", 1, 1)])

    def test_grants_are_board_specific_and_require_complete_permission_windows(self):
        ticket(self.b_car, "2025-06-12", 100000, 1)
        self.assertEqual(self.results(), [("tony", 1, 0)])
        self.share(self.b, self.ab, metrics=["counts", "fines"], boards=["most_wanted"])
        self.assertEqual(self.results(), [("jacob", 1, 1), ("tony", 2, 0)])
        self.assertEqual(self.results("biggest_taxpayer"), [("tony", 1, 0)])
        self.assertEqual(self.results("most_improved"), [("tony", 1, 0)])
        self.ab.accepted_at = datetime(2025, 5, 31, 16, tzinfo=UTC)
        self.ab.save()
        self.share(self.b, self.ab, history=False)
        self.assertEqual(self.results()[0], ("jacob", 1, 1))
        self.assertEqual(self.results(period="year"), [("tony", 1, 0)])
        self.assertEqual(self.results("most_improved"), [("tony", 1, 0)])
        self.ab.accepted_at = datetime(2025, 6, 1, 16, tzinfo=UTC)
        self.ab.save()
        self.assertEqual(self.results(), [("tony", 1, 0)])
        self.share(self.b, self.ab)
        self.assertEqual(self.results()[0], ("jacob", 1, 1))
        self.share(self.b, self.ab, metrics=[], boards=[])
        self.assertEqual(self.results(), [("tony", 1, 0)])

    def test_grace_period_late_issuances_and_award_recalculation(self):
        self.share(self.b, self.ab, metrics=["counts"], boards=["most_wanted"])
        self.today.return_value = date(2025, 3, 7)
        url = ROOT + "awards/?month=2025-02"
        self.assertEqual(
            self.a.get(url).json(), {"month": "2025-02", "finalized": False, "awards": []}
        )
        self.today.return_value = date(2025, 3, 8)
        self.assertEqual(
            self.a.get(ROOT + "awards/").json(),
            {
                "month": "2025-02",
                "finalized": True,
                "awards": ["ticket_free_month"],
            },
        )
        ticket(self.a_car, "2025-02-27")
        self.assertEqual(self.a.get(url).json()["awards"], ["most_wanted"])
        ticket(self.b_car, "2025-02-28")
        self.assertEqual(self.a.get(url).json()["awards"], ["most_wanted"])
        self.share(self.b, self.ab, metrics=[], boards=[])
        self.assertEqual(self.a.get(url).json()["awards"], [])
        MonitoringSpan.objects.filter(vehicle=self.c_car).delete()
        self.assertEqual(self.c.get(url).json()["awards"], [])

    def test_badge_privacy_titles_and_extra_facts_follow_active_permissions(self):
        for _ in range(5):
            ticket(self.a_car, "2024-06-07", fine=20000)
        ticket(enroll(self.tony, "us-ny-syracuse"), "2024-06-07")
        ticket(enroll(self.tony, "us-dc-washington"), "2024-06-07", fine=None)
        self.share(self.b, self.ab, metrics=["counts"], boards=["most_wanted"])
        url = ROOT + "badges/"
        owner = self.a.get(url).json()
        self.assertCountEqual(
            owner["badges"],
            [
                "first_offense",
                "city_sponsor",
                "municipal_investor",
                "inflation",
                "urban_legend",
                "speedrun",
                "tourist",
                "reformed_citizen",
                "local_celebrity",
            ],
        )
        self.assertIsNone(owner["equipped"])
        self.assertEqual(self.b.put(url, {"badge": "speedrun"}, format="json").status_code, 400)
        result = self.a.put(url, {"badge": "speedrun"}, format="json")
        self.assertEqual(result.json()["equipped"], "speedrun")
        stats = f"{ROOT}{self.ab.pk}/stats/"
        self.assertEqual(self.b.get(stats).json(), {})
        self.share(self.a, self.ab, ["counts", "badges"], ["most_wanted"])
        shown = self.b.get(stats).json()
        self.assertEqual(shown["badges"], ["first_offense"])
        self.assertIsNone(shown["equipped"])
        self.assertNotIn("fines", shown)
        self.share(
            self.a, self.ab, ["badges"], [], extra=["speedrun", "tourist", "reformed_citizen"]
        )
        self.assertEqual(self.b.get(stats).json(), {"badges": [], "equipped": None})
        self.share(self.a, self.ab, ["counts", "badges"], ["most_wanted"], extra=awards.EXTRA)
        visible = self.b.get(stats).json()
        self.assertCountEqual(
            visible["badges"], ["first_offense", "speedrun", "tourist", "local_celebrity"]
        )
        self.assertEqual(visible["equipped"], "speedrun")
        self.assertEqual(self.c.get(stats).status_code, 404)
        self.assertEqual(self.c.get(f"{ROOT}{self.ac.pk}/stats/").json(), {})
        self.share(self.a, self.ab, ["counts", "badges"], [], extra=["speedrun"])
        self.assertEqual(self.b.get(stats).json()["badges"], ["first_offense", "speedrun"])
        self.assertIsNone(self.a.put(url, {"badge": None}, format="json").json()["equipped"])
        self.a.put(url, {"badge": "speedrun"}, format="json")
        Ticket.objects.all().delete()
        self.assertIsNone(self.a.get(url).json()["equipped"])
        self.assertIsNone(self.b.get(stats).json()["equipped"])

    def test_invalid_periods_consent_and_browser_read_boundaries(self):
        for params in [
            {"board": "unlisted"},
            {"period": "day"},
            {"period": "all", "board": "most_improved"},
        ]:
            self.assertEqual(self.a.get(ROOT + "leaderboard/", params).status_code, 400)
        for month in ["1999-12", "2025-13", "2025-07", "nonsense"]:
            self.assertEqual(self.a.get(ROOT + "awards/", {"month": month}).status_code, 400)
        for payload in [
            {"metrics": ["counts"], "boards": ["high_roller"]},
            {"metrics": ["counts"], "extra_badges": ["tourist"]},
        ]:
            self.assertEqual(
                self.a.put(f"{ROOT}{self.ab.pk}/sharing/", payload, format="json").status_code, 400
            )
        for path in ["leaderboard/", "awards/", "badges/"]:
            self.assertEqual(APIClient().get(ROOT + path).status_code, 401)
            self.assertEqual(self.a.get(WEB + path).status_code, 403)
            self.assertEqual(
                self.a.get(WEB + path, HTTP_X_CURBWATCH_OWNER=str(self.tony.pk)).json(),
                self.a.get(ROOT + path).json(),
            )

    def test_feed_rechecks_reader_rank_and_monthly_award(self):
        from core.friends import feed
        from core.friends.models import FriendSharing

        self.share(self.b, self.ab, metrics=["counts", "activity"], boards=["most_wanted"])
        FriendSharing.objects.update(updated_at=BEGIN)
        ticket(self.b_car, "2025-05-18")
        self.today.return_value = date(2025, 6, 7)
        feed.publish()
        self.assertEqual(self.a.get(ROOT + "feed/").json()["count"], 0)
        self.today.return_value = date(2025, 6, 8)
        ticket(self.a_car, "2025-06-08")
        feed.publish()
        feed.publish()
        data = self.a.get(ROOT + "feed/").json()["results"]
        self.assertCountEqual(
            [(e["event"], e["value"]) for e in data],
            [("award", "2025-05:most_wanted"), ("rank", "most_wanted:2")],
        )
        self.assertEqual(self.b.get(ROOT + "feed/?sent=true").json()["count"], 0)
        self.assertEqual(self.c.get(ROOT + "feed/").json()["count"], 0)
        Ticket.objects.all().delete()
        self.assertEqual(self.a.get(ROOT + "feed/").json()["count"], 0)
