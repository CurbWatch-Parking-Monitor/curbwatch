import json
import uuid
from datetime import timedelta

from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from jsonschema import Draft202012Validator
from rest_framework.test import APIClient, APITestCase

from core.analytics import SCHEMA, VALIDATORS, prune_events
from core.models import AnalyticsEvent, AnalyticsSubject, User

from .test_api import API, CACHE, PROFILE

PATH = API + "analytics/events/"
WEB = API + "web/"


def event(**kwargs):
    return {
        "event_name": "duration_selected",
        "event_version": 1,
        "event_id": str(uuid.uuid4()),
        "session_id": str(uuid.uuid4()),
        "sequence": 1,
        "occurred_at": timezone.now().strftime("%Y-%m-%dT%H:%M:00Z"),
        "surface": "ios",
        "event_data": {"hours": 2},
    } | kwargs


@override_settings(CACHES=CACHE)
class AnalyticsTests(APITestCase):
    def setUp(self):
        cache.clear()
        signup = self.client.post(API + "auth/signup/", PROFILE, format="json")
        self.client.credentials(HTTP_AUTHORIZATION="Bearer " + signup.json()["token"])

    def submit(self, body):
        return self.client.post(PATH, body, format="json")

    def test_retries_are_atomic_and_scoped(self):
        first = event()
        self.assertEqual(self.submit(first).json(), {"accepted": 1, "duplicates": 0})
        row = AnalyticsEvent.objects.get()
        self.assertEqual(row.data, {"hours": 2})
        self.assertNotIn(first["event_id"], row.event_key)
        self.assertNotIn(first["session_id"], row.session_key)
        self.assertNotEqual(row.event_key, row.session_key)
        self.assertEqual(self.submit(first).json(), {"accepted": 0, "duplicates": 1})
        for conflict in [
            first | {"event_data": {"hours": 3}},
            first | {"event_id": str(uuid.uuid4())},
        ]:
            response = self.submit({"events": [event(), conflict]})
            self.assertEqual(response.status_code, 409)
            self.assertEqual(response.json()["index"], 1)
        self.assertEqual(self.submit({"events": [first, first]}).status_code, 409)
        self.assertEqual(AnalyticsEvent.objects.count(), 1)
        self.assertEqual(self.submit({"events": [first, event()]}).json()["accepted"], 1)
        User.objects.get().delete()
        self.assertFalse(AnalyticsSubject.objects.exists())
        self.assertFalse(AnalyticsEvent.objects.exists())

    def test_reject_unknown_sensitive_or_malformed_events_without_echo(self):
        for invalid in [
            event(event_data={"hours": True}),
            event(event_data={"hours": 25}),
            event(event_data={"hours": 1, "plate": "private-data"}),
            event(event_name="parking_started", event_data={}),
            event(event_name="pwa_installed", event_data={}),
            event(
                event_name="registration_entered",
                event_data={"method": "typed", "correction": "edited"},
            ),
            event(surface="web"),
            event(user="private-data"),
            event(sequence=0),
            event(event_version=2),
            event(occurred_at="2026-02-30T18:00:00Z"),
            event(occurred_at="2000-01-30T18:00:00Z"),
            event(event_id="private-data"),
        ]:
            with self.subTest(invalid=invalid):
                response = self.submit({"events": [event(), invalid]})
                self.assertEqual(response.status_code, 400, response.content)
                self.assertEqual(response.json()["index"], 1)
                self.assertNotIn(b"private-data", response.content)
                self.assertEqual(response["Cache-Control"], "private, no-store")
        for raw in [
            b'{"events":[],"events":[]}',
            b'{"data":{"x":1,"x":1}}',
            b'{"x":1.0}',
            b'{"x":NaN}',
            b"\xff",
        ]:
            response = self.client.post(PATH, raw, content_type="application/json")
            self.assertEqual(response.status_code, 400)
            self.assertEqual(response.json()["code"], "invalid_json")
        self.assertEqual(
            self.client.post(PATH, b"x" * 32769, content_type="application/json").status_code, 413
        )
        self.assertFalse(AnalyticsSubject.objects.exists())

    def test_web_requires_session_csrf_owner_and_browser_surface(self):
        browser = APIClient(enforce_csrf_checks=True)
        browser.get(WEB + "bootstrap/", secure=True)
        origin = {"secure": True, "HTTP_ORIGIN": "https://testserver", "format": "json"}
        login = browser.post(
            WEB + "auth/login/",
            PROFILE,
            **origin,
            HTTP_X_CSRFTOKEN=browser.cookies["csrftoken"].value,
        )
        self.assertEqual(login.status_code, 200, login.content)
        path = WEB + "analytics/events/"
        data = event(surface="pwa", event_name="pwa_installed", event_data={})
        self.assertIn(self.client.post(path, data, format="json").status_code, (401, 403))
        self.assertEqual(browser.post(PATH, event(), **origin).status_code, 401)
        self.assertEqual(browser.post(path, data, **origin).status_code, 403)
        origin["HTTP_X_CSRFTOKEN"] = browser.cookies["csrftoken"].value
        self.assertEqual(browser.post(path, data, **origin).status_code, 403)
        origin["HTTP_X_CURBWATCH_OWNER"] = "-1"
        self.assertEqual(browser.post(path, data, **origin).status_code, 403)
        origin["HTTP_X_CURBWATCH_OWNER"] = str(User.objects.get().pk)
        self.assertEqual(browser.post(path, event(), **origin).status_code, 400)
        self.assertEqual(browser.post(path, data, **origin).status_code, 200)
        self.assertEqual(browser.post(WEB + "auth/logout/", {}, **origin).status_code, 204)
        self.assertIn(browser.post(path, data, **origin).status_code, (401, 403))
        self.assertEqual(AnalyticsEvent.objects.count(), 1)

    def test_logout_staff_and_batch_limits(self):
        self.assertEqual(self.submit({"events": [event() for _ in range(26)]}).status_code, 400)
        self.assertEqual(self.submit({"events": []}).status_code, 400)
        self.assertEqual(
            self.client.post(PATH + "?city=x", event(), format="json").status_code, 400
        )
        User.objects.update(is_staff=True)
        self.assertEqual(self.submit(event()).json()["excluded"], 1)
        self.assertFalse(AnalyticsSubject.objects.exists())
        self.client.post(API + "auth/logout/")
        self.assertEqual(self.submit(event()).status_code, 401)

    def test_catalog_branches_and_retention(self):
        schema = Draft202012Validator(SCHEMA)
        self.assertEqual(len(VALIDATORS), 25)
        for name, validator in VALIDATORS.items():
            props = validator.schema["oneOf"][0]["properties"]["event_data"]["properties"]
            fields = {}
            for field, rule in props.items():
                if "$ref" in rule:
                    rule = SCHEMA["$defs"][rule["$ref"].split("/")[-1]]
                fields[field] = rule.get("enum", [rule.get("minimum", "unknown")])[0]
                if rule.get("type") == "boolean":
                    fields[field] = False
            if name == "parking_choice":
                fields["alternatives"] = "one"
            if name == "registration_entered":
                fields["correction"] = "not_applicable"
            sample = event(event_name=name, event_data=fields, surface="web")
            self.assertTrue(schema.is_valid(sample), json.dumps(sample))
            self.assertTrue(validator.is_valid(sample))
            sample["event_data"]["extra"] = True
            self.assertFalse(schema.is_valid(sample))
            self.assertFalse(validator.is_valid(sample))
        self.submit(event())
        prune_events(timezone.now() + timedelta(days=89))
        self.assertTrue(AnalyticsEvent.objects.exists())
        prune_events(timezone.now() + timedelta(days=91))
        self.assertFalse(AnalyticsEvent.objects.exists())
        self.assertFalse(AnalyticsSubject.objects.exists())
