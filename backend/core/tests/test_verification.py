import re
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from threading import Barrier
from unittest.mock import patch

from django.core import mail
from django.core.cache import cache
from django.db import connections
from django.test import TransactionTestCase, override_settings
from django.urls import reverse
from django.utils import timezone
from rest_framework.test import APIClient, APITestCase

from core.delivery import flush_deliveries, reset_code, verification_code
from core.models import Delivery, EmailChallenge, PasswordChallenge, Session, User
from core.tasks import dispatch

from .test_api import API, AUTH, CACHE, PROFILE

REQUEST = AUTH + "email-verification/"
CONFIRM = REQUEST + "confirm/"
WEB = API + "web/"


@override_settings(
    CACHES=CACHE,
    MAIL_ENABLED=True,
    EMAIL_BACKEND="django.core.mail.backends.locmem.EmailBackend",
)
class VerificationTests(APITestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)

    def signup(self):
        payload = dict(PROFILE, email_verified=True, verified_email_digest="forged")
        response = self.client.post(AUTH + "signup/", payload, format="json")
        self.assertEqual(response.status_code, 201, response.content)
        self.assertFalse(response.json()["user"]["email_verified"])
        self.assertNotIn("verified_email_digest", response.json()["user"])
        self.client.credentials(HTTP_AUTHORIZATION="Bearer " + response.json()["token"])
        return User.objects.get()

    def confirm(self, code):
        return self.client.post(CONFIRM, {"code": code}, format="json")

    def test_signup_delivery_confirmation_and_replay(self):
        user = self.signup()
        self.assertEqual(user.verified_email_digest, "")
        self.assertEqual(len(mail.outbox), 0)
        self.assertEqual(flush_deliveries(), {"sent": 1})
        message = mail.outbox[0]
        self.assertEqual(message.to, [PROFILE["email"].lower()])
        self.assertIn("Verify", message.subject)
        code = re.search(r"\b[0-9]{8}\b", message.body)[0]
        self.assertEqual(code, verification_code(EmailChallenge.objects.get()))
        self.assertFalse(self.client.get(AUTH + "me/").json()["email_verified"])
        response = self.confirm(code)
        self.assertEqual(response.status_code, 204)
        self.assertIn("no-store", response["Cache-Control"])
        self.assertFalse(EmailChallenge.objects.exists() or Delivery.objects.exists())
        self.assertTrue(self.client.get(AUTH + "me/").json()["email_verified"])
        self.assertEqual(self.confirm(code).status_code, 400)
        self.assertEqual(self.client.post(REQUEST).status_code, 204)
        self.assertFalse(Delivery.objects.exists())
        result = self.client.post(AUTH + "login/", PROFILE, format="json")
        self.assertTrue(result.json()["user"]["email_verified"])
        self.assertEqual(Delivery.objects.get().event, "login")

    def test_resend_rate_limit_and_replacement_cancel_pending_retry(self):
        self.signup()
        old = EmailChallenge.objects.get()
        with (
            patch("core.delivery.send_mail", side_effect=TimeoutError),
            self.assertLogs("core.delivery"),
        ):
            flush_deliveries()
        self.assertEqual(Delivery.objects.get().attempts, 1)
        blocked = self.client.post(REQUEST)
        self.assertEqual(blocked.status_code, 429)
        self.assertGreater(int(blocked["Retry-After"]), 0)
        self.assertEqual(EmailChallenge.objects.get(), old)
        EmailChallenge.objects.update(requested_at=timezone.now() - timedelta(minutes=1))
        self.assertEqual(self.client.post(REQUEST).status_code, 202)
        new = EmailChallenge.objects.get()
        self.assertNotEqual(new.pk, old.pk)
        self.assertEqual(Delivery.objects.get().verification, new)
        self.assertEqual(self.confirm(verification_code(old)).status_code, 400)
        self.assertEqual(self.confirm(verification_code(new)).status_code, 204)

    def test_exactly_eight_ascii_digits_as_a_string(self):
        self.signup()
        for invalid in ("123", "１２３４５６７８", "12345678\n", 12345678, None):
            self.assertIn("code", self.confirm(invalid).json())
        self.assertEqual(EmailChallenge.objects.get().failures, 0)
        with patch("core.verification.verification_code", return_value="01234567"):
            self.assertEqual(self.confirm("01234567").status_code, 204)

    def test_five_attempts_and_expired_cleanup(self):
        self.signup()
        code = verification_code(EmailChallenge.objects.get())
        wrong = f"{(int(code) + 1) % 100_000_000:08d}"
        for guess in [wrong] * 5 + [code]:
            self.assertEqual(self.confirm(guess).status_code, 400)
        self.assertEqual(EmailChallenge.objects.get().failures, 5)
        self.assertEqual(flush_deliveries(), {"cancelled": 1})
        EmailChallenge.objects.update(failures=0, expires_at=timezone.now())
        self.assertEqual(self.confirm(code).status_code, 400)
        with self.settings(SYNC_PUBLIC=False, ENABLE_CHECKS=False):
            dispatch()
        self.assertFalse(EmailChallenge.objects.exists() or Delivery.objects.exists())
        self.assertFalse(User.objects.get().email_verified)

    def test_existing_account_cannot_target_someone_else(self):
        first = self.signup()
        code = verification_code(EmailChallenge.objects.get())
        other = dict(PROFILE, email="second@example.invalid")
        account = User.objects.create_user(**other)
        client = APIClient()
        for path in (REQUEST, CONFIRM):
            self.assertEqual(client.post(path, {"code": code}, format="json").status_code, 401)
        login = client.post(AUTH + "login/", other, format="json").json()
        self.assertFalse(login["user"]["email_verified"])
        client.credentials(HTTP_AUTHORIZATION="Bearer " + login["token"])
        payload = {"email": first.email, "code": code}
        self.assertEqual(client.post(CONFIRM, payload, format="json").status_code, 400)
        self.assertEqual(client.post(REQUEST, payload, format="json").status_code, 202)
        self.assertTrue(EmailChallenge.objects.filter(user=account).exists())
        self.assertEqual(EmailChallenge.objects.get(user=first).failures, 0)
        self.assertEqual(self.confirm(code).status_code, 204)
        self.assertFalse(client.get(AUTH + "me/").json()["email_verified"])
        Session.objects.filter(user=account).update(expires_at=timezone.now())
        self.assertEqual(client.post(REQUEST).status_code, 401)

    def test_current_address_required_for_delivery_confirmation_and_status(self):
        user = self.signup()
        old = verification_code(EmailChallenge.objects.get())
        user.email = "new@example.invalid"
        user.save(update_fields=["email"])
        self.assertEqual(flush_deliveries(), {"cancelled": 1})
        self.assertEqual(self.confirm(old).status_code, 400)
        self.assertEqual(self.client.post(REQUEST).status_code, 202)
        flush_deliveries()
        self.assertEqual(mail.outbox[0].to, [user.email])
        self.assertEqual(
            self.confirm(verification_code(EmailChallenge.objects.get())).status_code, 204
        )
        user.refresh_from_db()
        user.email = user.email.upper()
        user.save()
        self.assertTrue(user.email_verified)
        user.email = PROFILE["email"]
        user.save(update_fields=["email"])
        self.assertFalse(self.client.get(AUTH + "me/").json()["email_verified"])

    def test_recovery_is_separate_and_revokes_pending_verification(self):
        user = self.signup()
        verify = verification_code(EmailChallenge.objects.get())
        reset = AUTH + "password-reset/"
        self.client.post(reset, {"email": user.email}, format="json")
        code = reset_code(PasswordChallenge.objects.get())
        self.assertEqual(self.confirm(code).status_code, 400)
        change = dict(email=user.email, new_password="DifferentSecret_123!", code=verify)
        url = reset + "confirm/"
        self.assertEqual(self.client.post(url, change, format="json").status_code, 400)
        change["code"] = code
        self.assertEqual(self.client.post(url, change, format="json").status_code, 204)
        self.assertFalse(EmailChallenge.objects.exists())
        self.assertFalse(Delivery.objects.filter(event="verify_email").exists())
        self.assertFalse(User.objects.get().email_verified)
        self.assertEqual(self.confirm(verify).status_code, 401)

    @override_settings(MAIL_ENABLED=False)
    def test_transport_unavailable_does_not_verify_or_break_signup(self):
        self.signup()
        self.assertEqual(self.client.post(REQUEST).status_code, 503)
        self.assertFalse(Delivery.objects.exists() or EmailChallenge.objects.exists())
        self.assertEqual(self.confirm("12345678").status_code, 400)
        with self.settings(MAIL_ENABLED=True):
            self.assertEqual(self.client.post(REQUEST).status_code, 202)

    def test_browser_session_csrf_owner_and_bootstrap(self):
        browser = APIClient(enforce_csrf_checks=True)
        browser.get(WEB + "bootstrap/", secure=True)

        def post(route, data, **headers):
            return browser.post(
                WEB + "auth/" + route,
                data,
                format="json",
                secure=True,
                HTTP_ORIGIN="https://testserver",
                HTTP_X_CSRFTOKEN=browser.cookies["csrftoken"].value,
                **headers,
            )

        path = "email-verification/"
        self.assertEqual(post(path, {}).status_code, 401)
        signup = post("signup/", PROFILE)
        self.assertFalse(signup.json()["user"]["email_verified"])
        code = verification_code(EmailChallenge.objects.get())
        for route in (path, path + "confirm/"):
            self.assertEqual(browser.post(WEB + "auth/" + route).status_code, 403)
            self.assertEqual(post(route, {}, HTTP_X_CURBWATCH_OWNER="-1").status_code, 403)
            self.assertEqual(post(route, {}, HTTP_AUTHORIZATION="Bearer x").status_code, 401)
        self.assertEqual(post(path, {}).status_code, 429)
        self.assertEqual(post(path + "confirm/", {"code": code}).status_code, 204)
        self.assertTrue(browser.get(WEB + "bootstrap/").json()["user"]["email_verified"])
        self.assertTrue(browser.get(WEB + "auth/me/").json()["email_verified"])

    def test_admin_cannot_edit_a_verification_delivery(self):
        self.signup()
        admin = User.objects.create_superuser(**dict(PROFILE, email="staff@example.invalid"))
        self.client.force_login(admin)
        item = Delivery.objects.get()
        url = reverse("admin:core_delivery_change", args=[item.pk])
        page = self.client.get(url)
        self.assertNotContains(page, str(item.verification.nonce))
        self.assertNotContains(page, 'name="state"')
        self.assertEqual(self.client.post(url, {"state": "pending"}).status_code, 403)


@override_settings(CACHES=CACHE, MAIL_ENABLED=True)
class ConcurrentVerificationTests(TransactionTestCase):
    available_apps = ["core"]

    def test_two_sessions_share_one_cooldown_and_one_success(self):
        cache.clear()
        self.addCleanup(cache.clear)
        User.objects.create_user(**PROFILE)
        clients = [APIClient(), APIClient()]
        for client in clients:
            login = client.post(AUTH + "login/", PROFILE, format="json").json()
            client.credentials(HTTP_AUTHORIZATION="Bearer " + login["token"])

        def race(path, data):
            barrier = Barrier(2)

            def post(client):
                try:
                    barrier.wait(timeout=5)
                    return client.post(path, data, format="json").status_code
                finally:
                    connections.close_all()

            with ThreadPoolExecutor(max_workers=2) as pool:
                return sorted(pool.map(post, clients, timeout=15))

        self.assertEqual(race(REQUEST, {}), [202, 429])
        code = verification_code(EmailChallenge.objects.get())
        self.assertEqual(race(CONFIRM, {"code": code}), [204, 400])
        self.assertTrue(User.objects.get().email_verified)
