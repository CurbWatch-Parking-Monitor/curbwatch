import json
from datetime import UTC, datetime, time, timedelta
from unittest.mock import patch

from django.contrib import admin
from django.contrib.auth.models import Permission
from django.core.exceptions import PermissionDenied
from django.db import connection
from django.test import TestCase, override_settings
from django.test.utils import CaptureQueriesContext
from django.urls import reverse
from django.utils import timezone
from rest_framework.test import APIClient

from core.analytics_reports import PARKING_PATH, summary
from core.models import AnalyticsEvent, AnalyticsReport, AnalyticsSubject, User

from .test_analytics import PATH, event
from .test_api import API, CACHE, CODE, PROFILE


class AnalyticsReports(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.admin = User.objects.create_superuser(**PROFILE)
        cls.staff = User.objects.create_user(
            **dict(PROFILE, email="staff@example.invalid"), is_staff=True
        )
        cls.now = datetime.combine(timezone.now().date() + timedelta(days=1), time(12), UTC)
        users = User.objects.bulk_create(
            [
                User(email=f"report{i}@example.invalid", date_joined=cls.now - timedelta(days=90))
                for i in range(50)
            ]
        )
        cls.subjects = AnalyticsSubject.objects.bulk_create(
            [AnalyticsSubject(user=u) for u in users]
        )
        cls.index = reverse("admin:index")

    def record(
        self,
        subjects,
        name="session_started",
        *,
        ago=0,
        session="test",
        seq=1,
        stamp=None,
        surface="ios",
        **data,
    ):
        AnalyticsEvent.objects.bulk_create(
            [
                AnalyticsEvent(
                    subject=subject,
                    name=name,
                    version=1,
                    surface=surface,
                    session_key=session,
                    sequence=seq,
                    event_key=f"private-{session}-{seq}",
                    occurred_at=stamp or self.now - timedelta(days=ago),
                    data=data,
                )
                for subject in subjects
            ]
        )

    def report(self, **kwargs):
        return summary(**({"staff": self.admin, "days": 7, "now": self.now} | kwargs))

    def grant(self, *names):
        self.staff.user_permissions.set(Permission.objects.filter(codename__in=names))
        self.client.force_login(self.staff)

    def test_deny_before_event_queries_and_no_raw_admin(self):
        for model in (AnalyticsSubject, AnalyticsEvent, AnalyticsReport):
            self.assertFalse(admin.site.is_registered(model))
        for perms in ((), ("view_user", "view_analyticsevent"), ("view_analyticsreport",)):
            self.grant(*perms)
            with CaptureQueriesContext(connection) as queries:
                page = self.client.get(self.index)
                self.assertNotContains(page, "Event analytics")
                with self.assertRaises(PermissionDenied):
                    self.report(staff=User.objects.get(pk=self.staff.pk))
            self.assertFalse(any('FROM "core_analyticsevent"' in q["sql"] for q in queries))
        for staff in (
            User(is_staff=False, is_superuser=True),
            User(is_staff=True, is_active=False, is_superuser=True),
        ):
            with self.assertRaises(PermissionDenied):
                self.report(staff=staff)
        with self.assertRaises(ValueError):
            self.report(days=31)

    def test_dashboard_permissions_periods_and_no_identifiers(self):
        self.record(self.subjects, ago=2)
        self.record(
            self.subjects, "activity_viewed", ago=2, seq=2, city=CODE, secret="private text"
        )
        self.grant("view_user", "view_analyticsreport")
        with patch("core.admin_site.utc_now", return_value=self.now):
            page = self.client.get(self.index, {"days": "unsupported"})
            self.assertContains(page, "Event analytics")
            self.assertContains(page, reverse("staff-analytics"))
            self.assertIn("no-store", page["Cache-Control"])
            report = page.context["analytics"]
            self.assertEqual(len(report["dates"]), 14)
            self.assertNotIn("activity_by_city", report["breakdowns"])
            self.assertNotContains(page, "Activity views by city")
            self.assertNotContains(page, "Parking journey")
            self.assertEqual(report["funnels"], {})
            self.grant("view_user", "view_analyticsreport", "view_city", "view_stay")
            for days in (7, 14, 30):
                page = self.client.get(self.index, {"days": days})
                report = page.context["analytics"]
                self.assertEqual(len(report["dates"]), days)
                self.assertEqual(len(page.context["activity"]["rows"]), days)
                self.assertContains(page, "Activity views by city")
                self.assertContains(page, "Parking journey")
                for private in (
                    "private-test",
                    "private text",
                    str(self.subjects[0].id),
                    "report0@example.invalid",
                    "session_key",
                    "subject_id",
                ):
                    self.assertNotIn(private, json.dumps(report))
                    self.assertNotContains(page, private)

    def test_rolling_distinct_accounts_utc_windows_and_activity_definition(self):
        first = self.now.replace(hour=0) - timedelta(days=6)
        self.record(self.subjects[:10], stamp=first - timedelta(days=29), session="past")
        self.record(self.subjects[10:20], stamp=first, session="first")
        self.record(self.subjects[10:20], stamp=first, session="second-device", surface="web")
        self.record(self.subjects[20:30], ago=1, session="yesterday")
        self.record(self.subjects[20:40], "reminder_observed", phase="opened")
        self.record(self.subjects[40:], "reminder_observed", phase="shown", session="shown")
        self.record(self.subjects[40:], "operation_finished", session="background")
        self.record(self.subjects[40:], "session_ended", session="ended")
        self.record(self.subjects[40:], stamp=self.now + timedelta(minutes=1), session="future")
        self.record(self.subjects[40:], session="late")
        AnalyticsEvent.objects.filter(session_key="late").update(
            received_at=self.now + timedelta(minutes=1)
        )
        with self.assertNumQueries(6):
            report = self.report()
        series = report["series"]
        self.assertEqual(series["active_1d"]["values"], [10, 0, 0, 0, 0, 10, 20])
        self.assertEqual(series["active_1d"]["states"], ["ok"] * 6 + ["partial"])
        self.assertEqual(series["active_7d"]["values"], [10, 10, 10, 10, 10, 20, 30])
        self.assertEqual(series["active_30d"]["values"], [20, 10, 10, 10, 10, 20, 30])
        self.assertEqual(
            report["breakdowns"]["active_by_surface"]["rows"],
            [{"key": "ios", "value": 30}, {"key": "web", "value": 10}],
        )
        self.assertEqual(report["through"], report["as_of"])
        self.assertEqual(report["dates"][0], first.date().isoformat())
        self.assertEqual(report["provisional_from"], (first.date() - timedelta(days=1)).isoformat())

    def test_suppression_coverage_missing_cities_and_eligibility(self):
        self.record(self.subjects[:11], ago=6)
        self.record(self.subjects[:10], "activity_viewed", seq=2, city=CODE)
        self.record(self.subjects[:10], "activity_viewed", seq=3, city="undisclosed")
        self.record(self.subjects[11:20], "ticket_opened", surface="pwa")
        self.record(self.subjects[20:22], "ticket_opened", surface="pwa")
        User.objects.filter(pk=self.subjects[20].user_id).update(is_staff=True)
        User.objects.filter(pk=self.subjects[21].user_id).update(is_active=False)
        self.record(self.subjects[:9], "portal_opened", seq=4, ago=1)
        report = self.report(days=14)
        series = report["series"]
        self.assertEqual(series["active_1d"]["states"][:7], ["unavailable"] * 7)
        self.assertEqual(series["active_1d"]["states"][-2:], ["suppressed", "partial"])
        self.assertEqual(series["active_1d"]["values"][-2:], [None, 19])
        self.assertEqual(series["active_7d"]["states"][-1], "suppressed")
        self.assertEqual(series["active_30d"]["states"][-1], "unavailable")
        groups = report["breakdowns"]
        self.assertEqual(groups["activity_by_city"]["rows"], [{"key": CODE, "value": 10}])
        self.assertEqual(
            groups["events_by_name"]["rows"],
            [
                {"key": "activity_viewed", "value": 10, "events": 20},
                {"key": "session_started", "value": 11, "events": 11},
            ],
        )
        self.assertNotIn("pwa", json.dumps(report))
        self.assertNotIn("undisclosed", json.dumps(report))
        self.subjects[0].user.delete()
        self.assertEqual(self.report()["breakdowns"]["activity_by_city"]["rows"], [])

    def test_small_complements_cannot_be_recovered_from_visible_totals(self):
        self.record(self.subjects[:11], "operation_finished", ago=7, session="history")
        self.record(self.subjects[:10], "activity_viewed", city=CODE)
        self.record(self.subjects[10:11], "activity_viewed", surface="web", city="undisclosed")
        report = self.report()
        self.assertEqual(report["series"]["active_7d"]["values"][-1], 11)
        self.assertEqual(report["breakdowns"]["active_by_surface"]["rows"], [])
        self.assertEqual(report["breakdowns"]["activity_by_city"]["rows"], [])

    def test_funnel_sequence_midnight_timeout_and_small_differences(self):
        opening = self.now.replace(hour=0) - timedelta(minutes=10)
        for step, name in enumerate(PARKING_PATH):
            self.record(
                self.subjects[: 40 - 10 * step],
                name,
                stamp=opening + timedelta(minutes=10 * step),
                seq=2 * step + 1,
            )
        self.record(self.subjects[30:40], "activity_viewed", seq=2, stamp=opening)
        self.record(
            self.subjects[10:20], "parking_choice", seq=7, stamp=opening + timedelta(minutes=31)
        )
        self.record(self.subjects[40:50], stamp=self.now, session="today")
        self.record(self.subjects[40:50], "street_selected", session="different", stamp=opening)
        self.assertNotIn("parking", self.report(now=opening + timedelta(minutes=29))["funnels"])
        parking = self.report()["funnels"]["parking"]
        self.assertEqual([s["value"] for s in parking["steps"]], [40, 30, 20, 10])
        self.assertEqual(parking["cohort_end"], opening.date().isoformat())
        self.record(
            self.subjects[10:11], "parking_choice", seq=8, stamp=opening + timedelta(minutes=30)
        )
        self.assertNotIn("parking", self.report()["funnels"])

    @override_settings(CACHES=CACHE)
    def test_ingestion_and_retry_reach_the_index_once(self):
        self.client.force_login(self.admin)
        self.assertContains(self.client.get(self.index), "No events meet the reporting threshold")
        self.record(self.subjects[:9], "duration_selected", stamp=timezone.now(), hours=2)
        self.assertNotContains(self.client.get(self.index), "Duration selected")
        client = APIClient()
        signup = client.post(
            API + "auth/signup/", dict(PROFILE, email="driver@example.invalid"), format="json"
        )
        client.credentials(HTTP_AUTHORIZATION="Bearer " + signup.json()["token"])
        row = event()
        for expected in (1, 0):
            self.assertEqual(client.post(PATH, row, format="json").json()["accepted"], expected)
        page = self.client.get(self.index)
        self.assertContains(page, "Duration selected")
        self.assertEqual(
            page.context["analytics"]["breakdowns"]["events_by_name"]["rows"],
            [{"key": "duration_selected", "value": 10, "events": 10}],
        )
