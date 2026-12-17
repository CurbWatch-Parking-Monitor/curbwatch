from django.test import TestCase, override_settings
from drf_spectacular.validation import validate_schema
from jsonschema import Draft202012Validator

from core.models import User

from .test_api import CACHE, PROFILE

PAGE = "/admin/api-docs/"
SPEC = PAGE + "openapi.json"
SCRIPT = PAGE + "scalar.js"
NATIVE = "/api/schema/"
ANALYTICS = PAGE + "analytics/"
CATALOG = ANALYTICS + "openapi.json"
CLIENT_SCHEMA = PAGE + "analytics-events-v1.schema.json"


@override_settings(CACHES=CACHE)
class StaffReferenceTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.user = User.objects.create_user(**PROFILE)

    def denied(self):
        for url in (
            PAGE,
            SPEC,
            SCRIPT,
            NATIVE,
            NATIVE + "?format=json",
            ANALYTICS,
            CATALOG,
            CLIENT_SCHEMA,
        ):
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

    def test_analytics_catalog_follows_the_client_contract_and_has_no_fake_operations(self):
        self.user.is_staff = True
        self.user.save()
        self.client.force_login(self.user)
        self.assertContains(self.client.get(PAGE), ANALYTICS)
        page = self.client.get(ANALYTICS)
        for text in (SCRIPT, CATALOG, CLIENT_SCHEMA, "telemetry: false"):
            self.assertContains(page, text)
        catalog = self.client.get(CATALOG)
        schema = self.client.get(CLIENT_SCHEMA)
        for response in (page, catalog, schema):
            self.assertIn("no-store", response["Cache-Control"])
            self.assertNotContains(response, self.user.email)
        spec = catalog.json()
        validate_schema(spec)
        self.assertEqual(spec["paths"], {})
        events = spec["x-curbwatch-analytics"]
        self.assertEqual(events, self.client.get(SPEC).json()["x-curbwatch-analytics"])
        self.assertEqual(events["status"], "client_ingestion")
        self.assertEqual(events["client_schema"], CLIENT_SCHEMA)
        self.assertNotContains(self.client.get(NATIVE + "?format=json"), "x-curbwatch-analytics")
        contract = schema.json()
        Draft202012Validator.check_schema(contract)
        validator = Draft202012Validator(contract)
        sample = contract["examples"][0]
        validator.validate(sample)
        validator.validate({"events": [sample]})
        branches = contract["$defs"]["event"]["oneOf"]
        self.assertEqual(len(branches), len(events["client"]))
        for branch in branches:
            properties = branch["properties"]
            name = properties["event_name"]["const"]
            entry = events["client"][name]
            self.assertEqual(entry["trigger"], branch["description"])
            self.assertEqual(entry["fields"], properties["event_data"].get("required", []))
        self.assertTrue(events["client"].keys().isdisjoint(events["backend"]))
        for name in events["client"].keys() | events["backend"].keys():
            self.assertIn(f"`{name}` ·", spec["info"]["description"])
        for name in events["backend"]:
            self.assertFalse(validator.is_valid(sample | {"event_name": name}))
        for name in (
            "parking_started",
            "parking_extended",
            "departure_reported",
            "enrollment_failed",
        ):
            self.assertIn(name, events["backend"])
        self.assertEqual(events["backend"]["parking_started"]["basis"], "record")
        self.assertEqual(events["backend"]["parking_extended"]["basis"], "transition")
        self.assertEqual(events["backend"]["nearby_resolved"]["basis"], "counter")
        data = {"channel": "web_push", "phase": "scheduled", "kind": "ending"}
        reminder = sample | {
            "event_name": "reminder_observed",
            "surface": "web",
            "event_data": data,
        }
        self.assertFalse(validator.is_valid(reminder))
        validator.validate(reminder | {"event_data": data | {"phase": "opened"}})
        validator.validate(
            sample | {"event_name": "reminder_follow_up", "event_data": {"action": "extend"}}
        )
        choice = {
            "level": "moderate",
            "action": "start",
            "alternatives": "one",
            "comparison": "high_to_lower",
        }
        parking = sample | {"event_name": "parking_choice", "event_data": choice}
        validator.validate(parking)
        for change in ({"level": "high"}, {"alternatives": "zero"}, {"hours": 2}):
            self.assertFalse(validator.is_valid(parking | {"event_data": choice | change}))
        self.assertFalse(
            validator.is_valid(sample | {"event_data": sample["event_data"] | {"plate": "TEST"}})
        )

    def test_developer_reference_requires_a_key_and_stays_separate(self):
        self.assertContains(self.client.get("/docs/"), "/api/public/v1/openapi.json")
        from core.developer.rest import schema

        self.assertEqual(self.client.get("/api/public/v1/openapi.json").status_code, 401)
        public = schema()
        self.assertNotIn("x-curbwatch-analytics", public)
        self.assertNotIn("parking_choice", str(public))
        self.assertTrue(all(path.startswith("/api/public/v1/") for path in public["paths"]))
