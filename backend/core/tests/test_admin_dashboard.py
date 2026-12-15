import uuid
from datetime import UTC, datetime, timedelta
from unittest.mock import patch

from django.contrib.admin.models import CHANGE, LogEntry
from django.contrib.auth.models import Permission
from django.contrib.contenttypes.models import ContentType
from django.contrib.staticfiles import finders
from django.test import TestCase
from django.urls import reverse

from core.models import (
    AbuseReport,
    ContactInquiry,
    GarageCar,
    Notification,
    PlateReview,
    Stay,
    TaskRun,
    Ticket,
    User,
    Vehicle,
)
from core.snapshots import prepare, publish

from .test_api import CODE, PROFILE, fixture


class AdminDashboard(TestCase):
    @classmethod
    def setUpTestData(cls):
        publish(CODE, prepare(CODE, fixture()))
        cls.staff = User.objects.create_user(**PROFILE, is_staff=True)
        cls.admin = User.objects.create_superuser(**dict(PROFILE, email="admin@example.invalid"))
        cls.vehicle = Vehicle.objects.create(user=cls.staff, city_id=CODE, state="NY", plate="HUSH")
        cls.ticket = Ticket.objects.create(vehicle=cls.vehicle, number="PRIVATE", details={})
        cls.index = reverse("admin:index")

    def grant(self, *names):
        self.staff.user_permissions.add(*Permission.objects.filter(codename__in=names))
        self.client.force_login(self.staff)

    def test_brand_and_staff_gate(self):
        self.assertRedirects(self.client.get(self.index), "/admin/login/?next=/admin/")
        login = self.client.get(reverse("admin:login"))
        self.assertContains(login, "CurbWatch Admin")
        self.assertNotContains(login, "Private API reference")
        for asset in (
            "admin.css",
            "admin.js",
            "overview.css",
            "icons.svg",
            "logo.svg",
            "inter.woff2",
        ):
            self.assertTrue(finders.find("admin/curbwatch/" + asset), asset)
        self.grant()
        response = self.client.get(self.index)
        self.assertContains(response, "Private API reference")
        self.assertIn("no-store", response["Cache-Control"])
        self.assertNotContains(response, "Celery runs")
        self.assertNotContains(response, "Users")
        self.assertNotContains(response, "Review queues")
        self.assertIsNone(response.context["activity"])

    def test_scoped_dashboard_and_action_history(self):
        for user in (self.staff, self.admin):
            for record in (self.vehicle, self.ticket):
                LogEntry.objects.create(
                    user=user,
                    content_type=ContentType.objects.get_for_model(record),
                    object_id=record.pk,
                    object_repr=str(record),
                    action_flag=CHANGE,
                )
        self.grant("add_vehicle", "view_ticket", "view_notification", "view_contactinquiry")
        response = self.client.get(self.index)
        self.assertContains(response, reverse("admin:core_vehicle_add"))
        listing = reverse("admin:core_vehicle_changelist")
        self.assertNotContains(response, f'href="{listing}"')
        self.assertEqual([t["model"] for t in response.context["totals"]], [Ticket])
        self.assertEqual([q["count"] for q in response.context["queues"]], [0])
        self.assertContains(response, "New contact inquiries")
        self.assertContains(response, "No activity in the last 14 days")
        self.assertContains(response, reverse("admin:core_ticket_change", args=[self.ticket.pk]))
        self.assertEqual(len(response.context["recent_actions"]), 1)
        for term in ("HUSH", "PRIVATE", "Abuse reports", "Parking stays", "Plate reviews", "Users"):
            self.assertNotContains(response, term)

    def test_monitored_vehicle_total_counts_registrations_across_cities_and_accounts(self):
        self.grant("view_vehicle")
        nyc = "us-ny-new-york-city"
        publish(nyc, prepare(nyc, fixture() | {"city": "New York City, NY"}))
        Vehicle.objects.create(
            user=self.staff, city_id=nyc, state="NY", plate="HUSH", license_type="PAS"
        )
        Vehicle.objects.create(user=self.admin, city_id=CODE, state="NY", plate="HUSH")
        Vehicle.objects.create(
            user=self.admin, city_id=CODE, state="PA", plate="HUSH", notifications_enabled=False
        )
        GarageCar.objects.create(user=self.staff, state="NY", plate="SAVED")

        response = self.client.get(self.index)
        (total,) = response.context["totals"]
        self.assertEqual(total["model"], Vehicle)
        self.assertEqual(total["count"], 2)
        self.assertContains(response, "Monitored vehicles<strong>2</strong>")
        self.assertNotContains(response, "HUSH")
        self.assertEqual(total["admin_url"], reverse("admin:core_vehicle_changelist"))
        listing = self.client.get(total["admin_url"])
        self.assertEqual(listing.context["cl"].result_count, 4)

        User.objects.filter(pk=self.admin.pk).update(is_active=False)
        response = self.client.get(self.index)
        self.assertEqual(response.context["totals"][0]["count"], 1)

    def test_activity_utc_boundaries_zero_days_and_totals(self):
        self.client.force_login(self.admin)
        now = datetime(2026, 3, 2, 1, tzinfo=UTC)
        first = now.replace(hour=0) - timedelta(days=6)
        for date in [first - timedelta(seconds=1), first, now, now + timedelta(hours=1)]:
            Stay.objects.create(
                user=self.staff,
                city_id=CODE,
                client_id=uuid.uuid4(),
                start=date,
                hours=1,
                latitude=43,
                longitude=-76,
                location_source="gps",
            )
        Notification.objects.create(ticket=self.ticket, event="new")
        Notification.objects.update(created_at=now)
        with patch("core.admin_site.utc_now", return_value=now):
            response = self.client.get(self.index, {"days": 7})
            self.assertEqual([t["count"] for t in response.context["totals"]], [2, 1, 4, 1])
            rows = response.context["activity"]["rows"]
            self.assertEqual(len(rows), 7)
            self.assertEqual(rows[0], (first.date(), 1, 0))
            self.assertEqual(rows[1][1:], (0, 0))
            self.assertEqual(rows[-1], (now.date(), 1, 1))
            self.assertContains(response, "View data")
            for period, expected in (("30", 30), ("100000", 14), ("invalid", 14)):
                result = self.client.get(self.index, {"days": period})
                self.assertEqual(len(result.context["activity"]["rows"]), expected)

    def test_run_and_review_links_open_the_counted_records(self):
        self.client.force_login(self.admin)
        self.assertContains(self.client.get(self.index), "No runs started in the last 24 hours")
        now = datetime(2026, 3, 2, 1, tzinfo=UTC)
        for state in TaskRun.State:
            for hours in (1, 25):
                TaskRun.objects.create(state=state, started_at=now - timedelta(hours=hours))
        for status in ("new", "resolved"):
            ContactInquiry.objects.create(status=status, message="private question")
            AbuseReport.objects.create(status=status, message="private report")
        for reviewed in (None, now):
            PlateReview.objects.create(
                user=self.staff,
                reason="churn" if reviewed else "additions",
                flagged_at=now,
                reviewed_at=reviewed,
                additions=5,
                stops=5,
                distinct_added=5,
                distinct_checked=0,
            )
        with patch("core.admin_site.utc_now", return_value=now):
            page = self.client.get(self.index)
        self.assertNotContains(page, "private question")
        self.assertNotContains(page, "private report")
        self.assertEqual(page.context["runs"]["total"], len(TaskRun.State))
        self.assertEqual(len(page.context["queues"]), 3)
        for link in [*page.context["runs"]["segments"], *page.context["queues"]]:
            with self.subTest(url=link["url"]):
                self.assertEqual(link["count"], 1)
                listing = self.client.get(link["url"])
                self.assertEqual(listing.status_code, 200)
                self.assertEqual(listing.context["cl"].result_count, 1)
