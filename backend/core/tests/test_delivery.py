import re
from datetime import UTC, datetime, timedelta
from unittest.mock import patch

import jwt
from cryptography.hazmat.primitives.asymmetric import ec
from django.core import mail
from django.core.cache import cache
from django.core.exceptions import ImproperlyConfigured
from django.test import SimpleTestCase, override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from config.delivery import delivery_providers
from core.delivery import flush_deliveries, reset_code
from core.models import City, Delivery, PasswordChallenge, PushDevice, Session, User, Vehicle
from core.schedule import next_night, nightly_window
from core.snapshots import prepare, publish
from core.tasks import dispatch, reconcile

from .test_api import API, AUTH, CACHE, CODE, PROFILE, fixture

DEVICE = API + "devices/current/"
TEST_PUSH = DEVICE + "test/"
CHANGE = AUTH + "password-change/"
RESET = AUTH + "password-reset/"


class CredentialTests(SimpleTestCase):
    def test_only_complete_credentials_select_a_channel(self):
        firebase = dict(
            private_key="key", project_id="project", client_email="email", token_uri="uri"
        )
        with patch("config.delivery.Path.is_file", return_value=False):
            self.assertEqual(delivery_providers("", "", "", "", "", None), set())
            self.assertEqual(delivery_providers("login", "", "team", "id", "", None), set())
            self.assertEqual(delivery_providers("", "key", "", "id", "pem", None), set())
            self.assertEqual(delivery_providers("login", "key", "team", "", "pem", None), {"mail"})
            self.assertEqual(delivery_providers("", "", "team", "id", "pem", None), {"ios"})
            self.assertEqual(delivery_providers("", "", "", "", "", firebase), {"android"})
            for incomplete in ({}, {"project_id": "project"}, firebase | {"private_key": " "}):
                with self.assertRaises(ImproperlyConfigured):
                    delivery_providers("", "", "", "", "", incomplete)


@override_settings(
    CACHES=CACHE,
    DELIVERY_PROVIDERS={"mail"},
    EMAIL_BACKEND="django.core.mail.backends.locmem.EmailBackend",
    PUSH_PLATFORMS=["ios", "android"],
    APNS_SANDBOX=True,
)
class DeliveryTests(APITestCase):
    def setUp(self):
        cache.clear()
        self.signin("signup/", PROFILE)
        self.user = User.objects.get()

    def signin(self, path, profile):
        response = self.client.post(AUTH + path, profile, format="json")
        self.client.credentials(HTTP_AUTHORIZATION="Bearer " + response.json()["token"])

    def register(self, platform="ios"):
        result = self.client.put(DEVICE, dict(platform=platform, token="AB" * 32), format="json")
        self.assertEqual(result.status_code, 204, result.content)

    def test_change_password_revokes_sessions_devices_and_recovery(self):
        self.register()
        self.signin("login/", PROFILE)
        self.register("android")
        self.client.post(RESET, {"email": self.user.email}, format="json")
        self.assertTrue(PasswordChallenge.objects.exists())
        self.assertEqual(Session.objects.count(), 2)
        self.assertEqual(PushDevice.objects.count(), 2)
        new = "  Correct horse-Jupiter93!  "
        result = self.client.post(
            CHANGE, {"current_password": PROFILE["password"], "new_password": new}, format="json"
        )
        self.assertEqual(result.status_code, 204)
        self.assertIn("no-store", result["Cache-Control"])
        self.assertFalse(Session.objects.exists() or PushDevice.objects.exists())
        self.assertFalse(
            PasswordChallenge.objects.exists() or Delivery.objects.filter(event="reset").exists()
        )
        self.assertEqual(self.client.get(AUTH + "me/").status_code, 401)
        self.client.credentials()
        self.assertEqual(self.client.post(AUTH + "login/", PROFILE, format="json").status_code, 401)
        self.signin("login/", dict(PROFILE, password=new))
        flush_deliveries()
        notices = [m for m in mail.outbox if "password changed" in m.subject]
        self.assertEqual(len(notices), 1)
        self.assertEqual(notices[0].to, [self.user.email])
        self.assertNotIn(new, notices[0].body)
        self.assertNotIn(PROFILE["password"], notices[0].body)

    def test_change_password_rejects_invalid_input_without_side_effects(self):
        current = PROFILE["password"]
        form = dict(current_password=current, new_password="NewSecret_4545!!")
        for data, field in [
            ({"new_password": form["new_password"]}, "current_password"),
            ({"current_password": current}, "new_password"),
            (dict(form, current_password="wrong"), "current_password"),
            (dict(form, new_password=current), "new_password"),
            (dict(form, new_password="weak"), "new_password"),
        ]:
            response = self.client.post(CHANGE, data, format="json")
            self.assertEqual(response.status_code, 400)
            self.assertIn(field, response.json())
        self.assertEqual(self.client.get(AUTH + "me/").status_code, 200)
        self.user.refresh_from_db()
        self.assertTrue(self.user.check_password(current))
        self.assertFalse(Delivery.objects.filter(event="password_changed").exists())
        Session.objects.update(expires_at=timezone.now())
        self.assertEqual(self.client.post(CHANGE, form, format="json").status_code, 401)
        self.client.credentials()
        self.assertEqual(self.client.post(CHANGE, form, format="json").status_code, 401)

    @override_settings(DELIVERY_PROVIDERS=frozenset())
    def test_change_password_only_affects_caller_without_mail(self):
        self.register()
        self.signin("signup/", dict(PROFILE, email="another@example.invalid"))
        form = dict(
            email=self.user.email,
            current_password=PROFILE["password"],
            new_password="FreshSecret_4545!!",
        )
        self.assertEqual(self.client.post(CHANGE, form, format="json").status_code, 204)
        self.user.refresh_from_db()
        self.assertTrue(self.user.check_password(PROFILE["password"]))
        self.assertEqual(Session.objects.get().user, self.user)
        self.assertEqual(PushDevice.objects.get().session.user, self.user)
        self.assertFalse(Delivery.objects.filter(event="password_changed").exists())

    def test_reset(self):
        self.signin("login/", PROFILE)
        self.register()
        for email in ["unknown@example.invalid", PROFILE["email"], PROFILE["email"].lower()]:
            self.assertEqual(
                self.client.post(RESET, dict(email=email), format="json").status_code, 202
            )
        flush_deliveries()
        self.assertEqual(len(mail.outbox), 3)
        self.assertTrue(all(m.to == [self.user.email] for m in mail.outbox))
        code = re.search(r"\d{8}", mail.outbox[-1].body)[0]
        form = dict(email=self.user.email, code=code, new_password="AnotherSecret__739D")
        confirm = RESET + "confirm/"
        self.assertEqual(
            self.client.post(confirm, dict(form, new_password="a"), format="json").status_code, 400
        )
        self.assertEqual(self.client.post(confirm, form, format="json").status_code, 204)
        self.assertEqual(self.client.post(confirm, form, format="json").status_code, 400)
        self.user.refresh_from_db()
        self.assertTrue(self.user.check_password(form["new_password"]))
        self.assertFalse(Session.objects.exists() or PushDevice.objects.exists())
        flush_deliveries()
        self.assertIn("password changed", mail.outbox[-1].subject)

    def test_guess_limit_and_expiry(self):
        self.client.post(RESET, dict(email=self.user.email), format="json")
        c = PasswordChallenge.objects.get()
        code = reset_code(c)
        incorrect = f"{(int(code) + 1) % 100000000:08d}"
        for guess in [incorrect] * 5 + [code]:
            self.assertEqual(
                self.client.post(
                    RESET + "confirm/",
                    dict(email=self.user.email, code=guess, new_password="AnotherSecret__739D"),
                    format="json",
                ).status_code,
                400,
            )
        PasswordChallenge.objects.update(failures=0, expires_at=timezone.now())
        flush_deliveries()
        self.assertEqual(Delivery.objects.get(event="reset").state, "cancelled")

    @override_settings(DELIVERY_PROVIDERS=frozenset())
    def test_reset_requires_smtp_credentials(self):
        self.assertEqual(
            self.client.post(RESET, dict(email=self.user.email), format="json").status_code, 503
        )

    @override_settings(PUSH_PLATFORMS=["ios"])
    def test_android_registration_requires_firebase_credentials(self):
        data = dict(platform="android", token="x" * 32)
        self.assertEqual(self.client.put(DEVICE, data, format="json").status_code, 503)
        self.assertFalse(PushDevice.objects.exists())

    def test_ios_registration_requires_working_channel_and_matching_environment(self):
        data = dict(platform="ios", token="AB" * 32, apns_environment="production")
        with self.settings(PUSH_PLATFORMS=[]):
            self.assertEqual(self.client.put(DEVICE, data, format="json").status_code, 503)
            self.assertEqual(self.client.post(TEST_PUSH).status_code, 503)
        self.assertEqual(self.client.put(DEVICE, data, format="json").status_code, 409)
        self.assertFalse(PushDevice.objects.exists())
        with self.settings(APNS_SANDBOX=False):
            self.assertEqual(self.client.put(DEVICE, data, format="json").status_code, 204)
        self.assertEqual(PushDevice.objects.get().token, "ab" * 32)
        with self.settings(PUSH_PLATFORMS=[]):
            self.assertEqual(self.client.delete(DEVICE).status_code, 204)
        self.assertFalse(PushDevice.objects.exists())

    @override_settings(APNS_SANDBOX=False, APNS_TEAM_ID="TESTTEAM", APNS_KEY_ID="TESTKEY")
    @patch("core.delivery._apple_token", None)
    @patch("core.delivery.httpx.Client")
    def test_production_ticket_alerts_are_signed_and_private(self, client):
        key = ec.generate_private_key(ec.SECP256R1())
        self.events()
        apple = client.return_value.__enter__.return_value.post
        apple.return_value.status_code = 200
        with self.settings(APNS_PRIVATE_KEY=key):
            flush_deliveries()
        client.assert_called_with(http2=True, timeout=10)
        self.assertEqual(apple.call_count, 2)
        titles = []
        for call in apple.call_args_list:
            self.assertEqual(call.args[0], "https://api.push.apple.com/3/device/" + "ab" * 32)
            headers = call.kwargs["headers"]
            self.assertEqual(headers["apns-topic"], "com.curbwatch.app")
            self.assertEqual(headers["apns-push-type"], "alert")
            token = headers["authorization"].removeprefix("bearer ")
            self.assertEqual(jwt.get_unverified_header(token)["kid"], "TESTKEY")
            claims = jwt.decode(token, key.public_key(), algorithms=["ES256"])
            self.assertEqual(claims["iss"], "TESTTEAM")
            payload = call.kwargs["json"]
            self.assertEqual(payload["destination"], "vehicles")
            self.assertEqual(payload["aps"]["sound"], "default")
            self.assertNotIn("TEST123", str(payload))
            titles.append(payload["aps"]["alert"]["title"])
        self.assertCountEqual(titles, ["Parking ticket updated", "New parking ticket"])

    @patch("core.delivery.apple_authorization", return_value="test")
    @patch("core.delivery.httpx.Client")
    def test_preview_only_uses_this_session_and_expires(self, client, auth):
        self.register()
        self.signin("login/", PROFILE)
        self.assertEqual(self.client.post(TEST_PUSH).status_code, 409)
        data = dict(platform="ios", token="CD" * 32, apns_environment="development")
        self.assertEqual(self.client.put(DEVICE, data, format="json").status_code, 204)
        self.assertEqual(self.client.post(TEST_PUSH).status_code, 202)
        preview = Delivery.objects.get(event="push_test")
        self.assertEqual(preview.device.token, "cd" * 32)
        self.assertIsNone(preview.notification)
        Delivery.objects.filter(pk=preview.pk).update(
            created_at=timezone.now() - timedelta(minutes=3)
        )
        self.assertEqual(self.client.post(TEST_PUSH).status_code, 202)
        self.assertEqual(self.client.post(TEST_PUSH).status_code, 429)
        apple = client.return_value.__enter__.return_value.post
        apple.return_value.status_code = 200
        flush_deliveries()
        apple.assert_called_once()
        self.assertTrue(apple.call_args.args[0].endswith("cd" * 32))
        self.assertEqual(apple.call_args.kwargs["headers"]["apns-expiration"], "0")
        self.assertEqual(apple.call_args.kwargs["json"]["destination"], "test")
        self.assertEqual(Delivery.objects.get(pk=preview.pk).state, "cancelled")
        self.client.credentials()
        self.assertEqual(self.client.post(TEST_PUSH).status_code, 401)

    def test_move_and_logout(self):
        self.register()
        self.register()
        self.signin("signup/", dict(PROFILE, email="other@example.invalid"))
        self.register()
        self.assertNotEqual(PushDevice.objects.get().session.user, self.user)
        self.client.post(AUTH + "logout/")
        self.assertFalse(PushDevice.objects.exists())
        self.assertEqual(self.client.delete(DEVICE).status_code, 401)

    def events(self):
        self.register()
        publish(CODE, prepare(CODE, fixture()))
        vehicle = Vehicle.objects.create(
            user=self.user, city=City.objects.get(), plate="TEST123", state="NY"
        )
        row = dict(ticket_number="X", status="open")
        reconcile(vehicle, [row])
        vehicle.last_success = timezone.now()
        reconcile(vehicle, [dict(row, balance=30)])
        changed = [dict(row, status="dismissed"), dict(row, ticket_number="Y")]
        reconcile(vehicle, changed)
        reconcile(vehicle, changed)

    @patch("core.delivery.apple_authorization", return_value="test")
    @patch("core.delivery.httpx.Client")
    @patch("core.delivery.google_credentials")
    @patch("core.delivery.httpx.post")
    def test_channels(self, fcm, creds, client, auth):
        self.register("android")
        self.signin("login/", PROFILE)
        self.events()
        apple = client.return_value.__enter__.return_value.post
        apple.return_value.status_code = 200
        fcm.return_value.status_code = 200
        creds.return_value.project_id = "test"
        flush_deliveries()
        self.assertEqual(apple.call_count, 2)
        self.assertEqual(fcm.call_count, 2)
        self.assertEqual(len(mail.outbox), 4)
        self.assertIn("api.sandbox.push.apple.com", apple.call_args.args[0])
        self.assertIn("/v1/projects/test/messages:send", fcm.call_args.args[0])
        for call in [apple.call_args, fcm.call_args]:
            self.assertNotIn("TEST123", str(call.kwargs["json"]))
        self.assertEqual(Delivery.objects.filter(state="sent").count(), 8)

    @patch("core.delivery.apple_authorization", return_value="test")
    @patch("core.delivery.httpx.Client")
    def test_retry_and_stale_device(self, client, auth):
        self.events()
        client.return_value.__enter__.return_value.post.return_value.status_code = 410
        with patch("core.delivery.send_mail", side_effect=TimeoutError):
            flush_deliveries()
        self.assertFalse(PushDevice.objects.exists())
        self.assertEqual(Delivery.objects.filter(state="pending", attempts=1).count(), 3)
        Delivery.objects.update(due=timezone.now())
        flush_deliveries()
        self.assertEqual(len(mail.outbox), 3)

    def test_nightly(self):
        zone = "America/New_York"
        start = datetime(2026, 3, 8, 4, tzinfo=UTC)
        due = next_night(start, zone)
        self.assertEqual(due, datetime(2026, 3, 8, 7, tzinfo=UTC))
        self.assertTrue(nightly_window(due, zone))
        self.assertFalse(nightly_window(due + timedelta(hours=3), zone))
        publish(CODE, prepare(CODE, fixture()))
        City.objects.update(next_check=start)
        with (
            patch("core.tasks.refresh.apply_async") as send,
            patch("core.tasks.timezone.now", return_value=start),
        ):
            dispatch()
            send.assert_not_called()
            self.assertEqual(City.objects.get().next_check, due)
