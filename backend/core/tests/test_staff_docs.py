from django.test import TestCase, override_settings
from drf_spectacular.validation import validate_schema

from core.models import User

from .test_api import CACHE, PROFILE

PAGE = "/admin/api-docs/"
SPEC = PAGE + "openapi.json"
SCRIPT = PAGE + "scalar.js"
NATIVE = "/api/schema/"


@override_settings(CACHES=CACHE)
class StaffReferenceTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.user = User.objects.create_user(**PROFILE)

    def denied(self):
        for url in (PAGE, SPEC, SCRIPT, NATIVE, NATIVE + "?format=json"):
            response = self.client.get(url)
            self.assertIn(response.status_code, (302, 403), url)
            if response.status_code == 302:
                self.assertTrue(response.url.startswith("/admin/login/?next="))
            self.assertNotIn(b"/api/v1/vehicles/", response.content)
            self.assertIn("no-store", response["Cache-Control"])

    def test_signed_out_regular_and_inactive_users(self):
        self.denied()
        self.client.force_login(self.user)
        self.denied()
        User.objects.filter(pk=self.user.pk).update(is_staff=True, is_active=False)
        self.denied()

    def test_app_credentials_do_not_grant_staff_access(self):
        User.objects.filter(pk=self.user.pk).update(is_staff=True)
        token = self.client.post(
            "/api/v1/auth/login/", PROFILE, content_type="application/json"
        ).json()["token"]
        self.client.defaults["HTTP_AUTHORIZATION"] = "Bearer " + token
        self.denied()

    def test_staff_and_admin_can_read_and_loss_of_staff_takes_effect(self):
        for superuser in (False, True):
            self.user.is_superuser = superuser
            self.user.is_staff = True
            self.user.save()
            self.client.force_login(self.user)
            self.assertContains(self.client.get("/admin/"), PAGE)
            response = self.client.get(PAGE)
            for text in (SPEC, SCRIPT, "persistAuth: false", "telemetry: false", "Private API"):
                self.assertContains(response, text)
            self.assertIn("no-store", response["Cache-Control"])
            self.assertNotContains(response, "api/public")
            schema = self.client.get(SPEC)
            self.assertIn("no-store", schema["Cache-Control"])
            spec = schema.json()
            validate_schema(spec)
            paths = spec["paths"]
            self.assertTrue(all(path.startswith("/api/v1/") for path in paths))
            self.assertIn("/api/v1/vehicles/", paths)
            self.assertNotIn("/api/v1/lookup/", paths)
            self.assertNotIn("/api/v1/web/lookup/", paths)
            self.assertIn("/api/v1/web/bootstrap/", paths)
            self.assertEqual(
                paths["/api/v1/web/tickets/"]["get"]["security"], [{"browserSession": []}]
            )
            self.assertEqual(paths["/api/v1/tickets/"]["get"]["security"], [{"bearerAuth": []}])
            overview = paths["/api/v1/web/streets/overview/"]["post"]
            self.assertEqual(overview["security"], [{"browserSession": []}])
            request = overview["requestBody"]["content"]["application/json"]["schema"]
            self.assertCountEqual(
                request["required"],
                ["code", "west", "east", "north", "south", "day", "start", "count"],
            )
            response = overview["responses"]["200"]["content"]["application/json"]["schema"]
            self.assertCountEqual(
                response["required"], ["unrated", "low", "moderate", "high", "weekday"]
            )
            login = paths["/api/v1/web/auth/login/"]["post"]
            self.assertIn("X-CSRFToken", [p["name"] for p in login["parameters"]])
            self.assertNotIn("LoginResult", str(login))
            self.assertNotContains(schema, self.user.email)
            native = self.client.get(NATIVE + "?format=json")
            self.assertEqual(native.status_code, 200)
            self.assertNotContains(native, "/api/v1/web/")
            self.assertIn("no-store", native["Cache-Control"])
            User.objects.filter(pk=self.user.pk).update(is_staff=False)
            self.denied()
            self.client.logout()

    def test_developer_reference_stays_public_and_separate(self):
        self.assertContains(self.client.get("/docs/"), "/api/public/v1/openapi.json")
        public = self.client.get("/api/public/v1/openapi.json").json()
        self.assertTrue(all(path.startswith("/api/public/v1/") for path in public["paths"]))
