from urllib.parse import urlencode
from uuid import UUID

from django.contrib.auth.models import Permission
from django.core.cache import cache
from django.test import Client, TestCase, override_settings
from django.urls import reverse

from core.models import AbuseReport, ContactInquiry, PlateReview, User

from .test_api import CACHE, PROFILE

URL = "/contact/submit/"
REPORT = dict(kind="abuse", category="monitoring", ongoing="unsure", message="Synthetic report")
INQUIRY = dict(kind="inquiry", topic="support", email="test@example.invalid", message="App help")


@override_settings(CACHES=CACHE)
class ContactForms(TestCase):
    def setUp(self):
        cache.clear()
        self.client = Client(enforce_csrf_checks=True)
        response = self.client.get(URL, secure=True)
        self.assertIn("no-store", response["Cache-Control"])
        self.token = response.json()["token"]

    def send(self, fields, origin="https://testserver"):
        return self.client.post(
            URL,
            urlencode(fields),
            content_type="application/x-www-form-urlencoded;charset=UTF-8",
            secure=True,
            HTTP_ORIGIN=origin,
            HTTP_X_CSRFTOKEN=self.token,
        )

    def test_separate_public_intake_and_private_workflow(self):
        response = self.send(dict(REPORT, status="resolved", internal_notes="Not a staff note"))
        self.assertEqual(response.status_code, 201, response.content)
        self.assertIn("no-store", response["Cache-Control"])
        self.assertEqual(set(response.json()), {"reference"})
        report = AbuseReport.objects.get()
        self.assertEqual(report.reference, UUID(response.json()["reference"]))
        self.assertEqual((report.email, report.plate, report.state), ("", "", ""))
        self.assertEqual((report.status, report.internal_notes), ("new", ""))
        self.assertFalse(ContactInquiry.objects.exists())
        self.assertFalse(PlateReview.objects.exists())
        self.assertFalse(User.objects.exists())
        result = self.send(INQUIRY)
        self.assertEqual(result.status_code, 201)
        inquiry = ContactInquiry.objects.get()
        self.assertEqual(str(inquiry.pk), result.json()["reference"])
        self.assertEqual((inquiry.email, inquiry.message), (INQUIRY["email"], "App help"))
        self.assertEqual(AbuseReport.objects.count(), 1)
        self.assertEqual(set(self.client.get(URL).json()), {"token"})
        self.assertEqual(self.client.get(URL + str(report.pk) + "/").status_code, 404)
        self.assertEqual(
            self.client.get(reverse("admin:core_abusereport_changelist")).status_code, 302
        )

    def test_optional_details_are_normalized(self):
        data = dict(REPORT, plate=" TEST-01 ", state="ny", email="safe@example.invalid")
        self.assertEqual(self.send(data).status_code, 201)
        report = AbuseReport.objects.get()
        self.assertEqual(
            (report.plate, report.state, report.email), ("TEST01", "NY", data["email"])
        )
        self.assertNotIn(data["email"], str(report))
        self.assertNotIn(report.plate, str(report))

    def test_rejects_missing_answers_invalid_data_and_cross_site_requests(self):
        self.assertEqual(self.client.post(URL, REPORT).status_code, 403)
        self.assertEqual(self.send(REPORT, "https://other.invalid").status_code, 403)
        self.assertEqual(self.send(dict(REPORT, kind="unknown")).status_code, 400)
        for fields in [
            dict(REPORT, category="", ongoing=""),
            dict(REPORT, category="bad", ongoing="maybe"),
            dict(REPORT, email="invalid", plate="??", state="1"),
            dict(REPORT, message="  "),
            dict(REPORT, message="a" * 4001),
            dict(INQUIRY, email=""),
            dict(INQUIRY, topic="abuse"),
        ]:
            with self.subTest(kind=fields["kind"]):
                response = self.send(fields)
                self.assertEqual(response.status_code, 400)
                self.assertIn("errors", response.json())
        self.assertFalse(ContactInquiry.objects.exists())
        self.assertFalse(AbuseReport.objects.exists())

    def test_throttles_are_separate(self):
        for _ in range(5):
            self.assertEqual(self.send(INQUIRY).status_code, 201)
        denied = self.send(INQUIRY)
        self.assertEqual(denied.status_code, 429)
        self.assertGreater(int(denied["Retry-After"]), 0)
        self.assertEqual(ContactInquiry.objects.count(), 5)
        self.assertEqual(self.send(REPORT).status_code, 201)


class ContactAdmin(TestCase):
    def test_inquiry_access_does_not_grant_access_to_abuse_reports(self):
        staff = User.objects.create_user(**PROFILE, is_staff=True)
        self.client.force_login(staff)
        report = AbuseReport.objects.create(
            category="harassment",
            ongoing="yes",
            message="<script>alert(1)</script>",
            email="safe@example.invalid",
            plate="SYN123",
        )
        inquiry = ContactInquiry.objects.create(
            topic="feedback", message="App feedback", email="example@example.invalid"
        )
        for model, item in (("contactinquiry", inquiry), ("abusereport", report)):
            listing = reverse(f"admin:core_{model}_changelist")
            detail = reverse(f"admin:core_{model}_change", args=[item.pk])
            self.assertEqual(self.client.get(listing).status_code, 403)
            self.assertEqual(self.client.get(detail).status_code, 403)
            staff.user_permissions.add(Permission.objects.get(codename="view_" + model))
            page = self.client.get(listing, {"q": str(item.reference), "status__exact": "new"})
            self.assertContains(page, str(item.reference))
            self.assertNotContains(page, item.email)
            self.assertNotContains(page, "SYN123")
            page = self.client.get(detail)
            self.assertContains(page, item.email)
            self.assertNotContains(page, "<script>alert(1)</script>")
            self.assertEqual(self.client.post(detail, {"status": "resolved"}).status_code, 403)
            staff.user_permissions.add(Permission.objects.get(codename="change_" + model))
            response = self.client.post(
                detail,
                {
                    "status": "review",
                    "internal_notes": "Review started",
                    "message": "Changed",
                    "email": "other@example.invalid",
                    "_save": "Save",
                },
            )
            self.assertEqual(response.status_code, 302)
            original = item.message, item.email
            item.refresh_from_db()
            self.assertEqual((item.status, item.internal_notes), ("review", "Review started"))
            self.assertEqual((item.message, item.email), original)
