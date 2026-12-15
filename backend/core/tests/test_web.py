import base64
from datetime import timedelta
from unittest.mock import patch

from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APIClient, APITestCase

from core.accounts import WEB_COOKIE
from core.models import ParkingReminder, PushDevice, Session, Ticket, Vehicle
from core.snapshots import prepare, publish
from core.webpush import flush_reminders

from .test_api import API, CACHE, CODE, PROFILE, fixture

WEB = API + "web/"


@override_settings(CACHES=CACHE)
class BrowserTests(APITestCase):
    def setUp(self):
        cache.clear()
        self.client = APIClient(enforce_csrf_checks=True)
        self.client.get(WEB + "bootstrap/", secure=True)

    def write(self, path, body=None, method="post"):
        return getattr(self.client, method)(
            WEB + path,
            body or {},
            format="json",
            secure=True,
            HTTP_X_CSRFTOKEN=self.client.cookies["csrftoken"].value,
            HTTP_ORIGIN="https://testserver",
        )

    def test_csrf_and_separate_sessions(self):
        for op in ["signup", "login", "password-reset", "password-reset/confirm"]:
            self.assertEqual(
                self.client.post(WEB + "auth/" + op + "/", PROFILE, format="json").status_code, 403
            )
        signup = self.write("auth/signup/", PROFILE)
        self.assertEqual(signup.status_code, 201, signup.content)
        self.assertNotIn("token", signup.json())
        cookie = signup.cookies[WEB_COOKIE]
        self.assertTrue(cookie["secure"] and cookie["httponly"])
        self.assertEqual(cookie["samesite"], "Lax")
        self.assertEqual(self.client.get(WEB + "auth/me/").json(), signup.json()["user"])
        self.assertEqual(
            self.client.get(WEB + "vehicles/", HTTP_X_CURBWATCH_OWNER="-1").status_code, 403
        )
        self.assertEqual(self.client.get(API + "auth/me/").status_code, 401)
        self.assertEqual(self.client.get(WEB + "parking/")["Cache-Control"], "private, no-store")
        self.assertEqual(self.client.post(WEB + "auth/logout/").status_code, 403)
        self.assertEqual(self.write("parking/", {"owner": -1}).status_code, 403)
        native = APIClient()
        native.credentials(HTTP_AUTHORIZATION="Bearer " + cookie.value)
        self.assertEqual(native.get(API + "auth/me/").status_code, 401)
        token = native.post(API + "auth/login/", PROFILE, format="json").json()["token"]
        native.credentials(HTTP_AUTHORIZATION="Bearer " + token)
        self.assertEqual(self.write("auth/logout/").status_code, 204)
        self.assertEqual(self.client.get(WEB + "auth/me/").status_code, 401)
        self.client.cookies[WEB_COOKIE] = token
        self.assertEqual(self.client.get(WEB + "auth/me/").status_code, 401)
        self.assertEqual(native.get(API + "auth/me/").status_code, 200)
        self.write("auth/login/", PROFILE)
        self.assertEqual(Session.objects.count(), 2)
        self.assertEqual(
            self.write(
                "auth/password-change/",
                {"current_password": PROFILE["password"], "new_password": "Fresh-only_237529x!"},
            ).status_code,
            204,
        )
        self.assertFalse(Session.objects.exists())

    def test_browser_history_filters_by_owned_vehicle(self):
        publish(CODE, prepare(CODE, fixture()))
        user_id = self.write("auth/signup/", PROFILE).json()["user"]["id"]
        for i in range(2):
            car = Vehicle.objects.create(
                city_id=CODE, user_id=user_id, state="NY", plate=f"TEST{i}"
            )
            Ticket.objects.create(vehicle=car, number=f"example-{i}", details={})
        response = self.client.get(WEB + "tickets/", {"vehicle": str(car.id)})
        self.assertEqual([row["number"] for row in response.json()["results"]], ["example-1"])
        self.assertEqual(self.client.get(WEB + "tickets/?vehicle=bad").status_code, 400)
        self.write("auth/signup/", {**PROFILE, "email": "second@example.invalid"})
        other = self.client.get(WEB + "tickets/", {"vehicle": str(car.id)})
        self.assertEqual(other.json()["count"], 0)

    def test_browser_app_requires_a_current_session(self):
        def locked():
            self.assertIsNone(self.client.get(WEB + "bootstrap/").json()["user"])
            self.assertEqual(self.client.get(WEB + "cities/").status_code, 401)
            self.assertEqual(self.write("streets/nearby/").status_code, 401)
            self.assertEqual(self.write("streets/viewport/").status_code, 401)
            self.assertEqual(self.write("streets/overview/").status_code, 401)
            self.assertEqual(self.write("lookup/").status_code, 401)
            self.assertEqual(self.write("vehicles/").status_code, 401)
            self.assertEqual(self.write("vehicles/garage/").status_code, 401)
            self.assertEqual(self.client.get(WEB + "tickets/").status_code, 401)
            self.assertEqual(self.write("reminders/", method="put").status_code, 401)

        locked()
        signup = self.write("auth/signup/", PROFILE).json()
        boot = self.client.get(WEB + "bootstrap/").json()
        self.assertEqual(boot["user"], signup["user"])
        self.assertEqual(boot["expires_at"], signup["expires_at"])
        self.assertEqual(self.client.get(WEB + "cities/").status_code, 200)
        point = {"latitude": 43, "longitude": -76}
        self.assertEqual(self.write("streets/nearby/", point).status_code, 200)
        Session.objects.update(expires_at=timezone.now())
        locked()
        self.assertEqual(self.client.get(API + "cities/").status_code, 200)

    @override_settings(ENABLE_CHECKS=True)
    @patch("core.private.syracuse_portal.check")
    def test_native_lookup_requires_a_live_account_and_shares_browser_limits(self, check):
        body = {"plate": "test01", "confirmed": True}
        native = APIClient()

        def locked():
            for path in ("lookup/", "vehicles/", "vehicles/garage/"):
                response = native.post(API + path, body, format="json")
                self.assertEqual(response.status_code, 401, path)
            self.assertEqual(native.get(API + "tickets/").status_code, 401)

        locked()
        self.write("auth/signup/", PROFILE)
        # A web cookie alone cannot authenticate a native request.
        native.cookies[WEB_COOKIE] = self.client.cookies[WEB_COOKIE].value
        locked()
        token = native.post(API + "auth/login/", PROFILE, format="json").json()["token"]
        native.credentials(HTTP_AUTHORIZATION="Bearer " + token)
        for invalid in (
            ["plate"],
            {"plate": "TEST01"},
            dict(body, confirmed="true"),
            dict(body, plate=123),
            dict(body, plate="test01\n"),
        ):
            self.assertEqual(native.post(API + "lookup/", invalid, format="json").status_code, 400)
        check.assert_not_called()
        check.return_value = [dict(ticket_number="SYN1", officer_id="S123", badge_number="0042")]
        result = native.post(API + "lookup/", body, format="json")
        self.assertEqual(result.json(), {"tickets": [{"ticket_number": "SYN1"}]})
        self.assertEqual(result["Cache-Control"], "private, no-store")
        self.assertEqual(self.write("lookup/", body).status_code, 429)
        self.assertFalse(Vehicle.objects.exists())
        self.assertEqual(native.post(API + "auth/logout/").status_code, 204)
        locked()
        token = native.post(API + "auth/login/", PROFILE, format="json").json()["token"]
        native.credentials(HTTP_AUTHORIZATION="Bearer " + token)
        Session.objects.filter(browser=False).update(expires_at=timezone.now())
        locked()
        check.assert_called_once_with("TEST01")

    def test_viewport_includes_crossing_streets_beyond_the_nearby_limit(self):
        self.write("auth/signup/", PROFILE)
        data = fixture()
        blocks = data["streets"][0]["blocks"]
        blocks.extend(dict(blocks[0], block=i) for i in range(300, 550))
        publish(CODE, prepare(CODE, data))
        bounds = dict(code=CODE, west=-76.105, east=-76.095, south=43.002, north=43.008)
        response = self.write("streets/viewport/", bounds)
        self.assertEqual(response.status_code, 200, response.content[:200])
        self.assertEqual(response["Cache-Control"], "private, no-store")
        result = response.json()
        self.assertFalse(result["truncated"])
        visible = result["snapshot"]["streets"][0]["blocks"]
        self.assertEqual(len({b["key"] for b in visible}), 251)
        self.assertNotIn(200, [b["block"] for b in visible])
        nearby = self.write("streets/nearby/", dict(latitude=43.005, longitude=-76.1)).json()
        self.assertTrue(nearby["truncated"])
        self.assertEqual(len(nearby["snapshot"]["streets"][0]["blocks"]), 250)
        self.assertIn(nearby["snapshot"]["streets"][0]["blocks"][0], visible)
        other = self.write("streets/viewport/", bounds | {"code": "us-dc-washington"})
        self.assertIsNone(other.json()["snapshot"])
        for invalid in [{"east": -76.11}, {"north": 44}, {"west": -180.1}, {"south": "nan"}]:
            self.assertEqual(self.write("streets/viewport/", bounds | invalid).status_code, 400)

    def test_overview_draws_the_whole_view_for_the_selected_time_window(self):
        self.write("auth/signup/", PROFILE)
        data = fixture()
        blocks = data["streets"][0]["blocks"]
        blocks.extend(dict(blocks[0], block=i) for i in range(300, 550))
        blocks.append(dict(blocks[0], block=600, lines=[[-76.25, 43, -76.25, 43.01]]))
        publish(CODE, prepare(CODE, data))
        bounds = dict(code=CODE, west=-76.2, east=-76.005, south=43.005, north=43.019)
        body = dict(**bounds, day=6, start=23, count=2)
        response = self.write("streets/overview/", body)
        self.assertEqual(response.status_code, 200, response.content[:200])
        self.assertEqual(response["Cache-Control"], "private, no-store")
        paths = response.json()
        # Sunday night and Monday morning overlap on the same comparable date.
        self.assertEqual(paths["moderate"].count("M"), 251)
        self.assertEqual(paths["unrated"].count("M"), 1)
        self.assertEqual(paths["low"] + paths["high"], "")
        self.assertRegex(paths["moderate"], r"^M -\d+ -\d+ L -\d+ -\d+")
        quiet = self.write("streets/overview/", body | {"start": 10}).json()
        self.assertEqual(quiet["low"], paths["moderate"])
        empty = self.write("streets/overview/", body | {"code": "us-dc-washington"})
        self.assertFalse(any(empty.json().values()))
        for invalid in [{"east": -75}, {"day": 7}, {"start": -1}, {"count": 26}]:
            self.assertEqual(self.write("streets/overview/", body | invalid).status_code, 400)

    @override_settings(ENABLE_CHECKS=True)
    @patch("core.private.syracuse_portal.check", return_value=[])
    def test_transient_lookup(self, check):
        self.write("auth/signup/", PROFILE)
        self.assertEqual(self.write("lookup/", ["plate"]).status_code, 400)
        self.assertEqual(self.write("lookup/", {"plate": None, "confirmed": True}).status_code, 400)
        self.assertEqual(self.write("lookup/", {"plate": "DEMO123"}).status_code, 400)
        check.assert_not_called()
        body = {"plate": "DEMO123", "confirmed": True}
        start = timezone.now().timestamp()
        with patch("core.private.time.time", return_value=start) as clock:
            self.assertEqual(self.write("lookup/", body).json(), {"tickets": []})
            for elapsed in (0, 60, 119):
                clock.return_value = start + elapsed
                response = self.write("lookup/", body)
                self.assertEqual(response.status_code, 429)
                self.assertEqual(response["Retry-After"], str(120 - elapsed))
            check.assert_called_once_with("DEMO123")
            self.assertEqual(self.write("lookup/", dict(body, plate="OTHER")).status_code, 200)
            clock.return_value = start + 120
            self.assertEqual(self.write("lookup/", body).status_code, 200)
            self.assertEqual(check.call_count, 3)
        self.assertFalse(Vehicle.objects.exists())

    @override_settings(ENABLE_CHECKS=True)
    @patch("core.private.syracuse_portal.check")
    def test_transient_lookup_omits_issuer_identifiers(self, check):
        self.write("auth/signup/", PROFILE)
        check.return_value = [dict(ticket_number="SYN1", officer_id="S123", badge_number="0042")]
        response = self.write("lookup/", {"plate": "DEMO123", "confirmed": True})
        self.assertEqual(response.json(), {"tickets": [{"ticket_number": "SYN1"}]})

    @override_settings(ENABLE_CHECKS=True)
    @patch("core.private.syracuse_portal.check", side_effect=ValueError)
    def test_failed_lookup_also_starts_the_cooldown(self, check):
        self.write("auth/signup/", PROFILE)
        body = {"plate": "TEST482", "confirmed": True}
        self.assertEqual(self.write("lookup/", body).status_code, 503)
        response = self.write("lookup/", dict(body, plate="test482"))
        self.assertEqual(response.status_code, 429)
        self.assertGreater(int(response["Retry-After"]), 118)
        check.assert_called_once_with("TEST482")

    @override_settings(WEB_PUSH_PUBLIC_KEY="example", WEB_PUSH_PRIVATE_KEY="example")
    @patch("core.webpush.send", return_value=True)
    def test_push_reminders(self, send):
        self.write("auth/signup/", PROFILE)
        pub = (
            ec.generate_private_key(ec.SECP256R1())
            .public_key()
            .public_bytes(Encoding.X962, PublicFormat.UncompressedPoint)
        )
        sub = {
            "endpoint": "https://fcm.googleapis.com/fcm/send/demo",
            "keys": {
                "auth": base64.urlsafe_b64encode(bytes(16)).decode(),
                "p256dh": base64.urlsafe_b64encode(pub).decode(),
            },
        }
        body = {
            "subscription": sub,
            "events": {"ended": (timezone.now() + timedelta(hours=1)).isoformat()},
        }
        self.assertEqual(self.write("reminders/", body, "put").status_code, 204)
        self.assertEqual(self.write("reminders/", body, "put").status_code, 204)
        self.assertEqual(ParkingReminder.objects.count(), 1)
        ParkingReminder.objects.update(due=timezone.now())
        flush_reminders()
        send.assert_called_once()
        self.assertFalse(ParkingReminder.objects.exists())
        self.assertEqual(self.write("push/", sub, "put").status_code, 204)
        self.assertTrue(PushDevice.objects.exists())
        self.assertTrue(self.client.get(WEB + "bootstrap/").json()["ticket_push"])
        self.assertEqual(self.write("reminders/", body, "put").status_code, 204)
        self.assertEqual(
            self.write("reminders/", {"subscription": sub, "events": {}}, "put").status_code,
            204,
        )
        self.assertFalse(ParkingReminder.objects.exists())
        self.assertEqual(
            self.write(
                "push/", {**sub, "endpoint": "https://example.invalid/bad"}, "put"
            ).status_code,
            400,
        )
        self.write("auth/logout/")
        self.assertFalse(PushDevice.objects.exists())
