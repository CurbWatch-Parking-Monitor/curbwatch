import re
from datetime import timedelta
from unittest.mock import patch

from django.core import mail
from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.delivery import flush_deliveries
from core.models import EmailChallenge, Session, SignupChallenge, User
from core.signup_verification import MAX_FAILURES

from .test_api import AUTH, CACHE, PROFILE

START = AUTH + "signup/code/"
FINISH = AUTH + "signup/"


@override_settings(
    CACHES=CACHE,
    DELIVERY_PROVIDERS={"mail"},
    EMAIL_BACKEND="django.core.mail.backends.locmem.EmailBackend",
)
class SignupVerification(APITestCase):
    def setUp(self):
        cache.clear()

    def start(self):
        response = self.client.post(START, PROFILE, format="json")
        self.assertEqual(response.status_code, 202, response.content)
        self.assertNotIn("token", response)
        pending = SignupChallenge.objects.get()
        self.assertNotIn(PROFILE["email"].lower().encode(), bytes(pending.recipient))
        self.assertEqual(flush_deliveries()["sent"], 1)
        pending.refresh_from_db()
        self.assertFalse(pending.recipient)
        self.assertIsNone(pending.due)
        self.assertEqual(mail.outbox[-1].to, [PROFILE["email"].lower()])
        self.assertNotIn(PROFILE["password"], mail.outbox[-1].body)
        return re.search(r"\b[0-9]{6}\b", mail.outbox[-1].body)[0]

    def finish(self, code, **changes):
        return self.client.post(FINISH, dict(PROFILE, code=code, **changes), format="json")

    def test_code_registration_verifies_only_the_challenged_address(self):
        code = self.start()
        self.assertEqual(self.finish(code, email="someone@example.org").status_code, 400)
        self.assertFalse(Session.objects.exists() or User.objects.exists())
        response = self.finish(
            code,
            email=PROFILE["email"].upper(),
            terms_version="2026-12-14",
            privacy_version="2026-12-14",
        )
        self.assertEqual(response.status_code, 201, response.content)
        self.assertTrue(response.json()["token"])
        self.assertTrue(User.objects.get().email_verified)
        self.assertFalse(EmailChallenge.objects.exists())
        self.assertFalse(SignupChallenge.objects.exists())
        self.assertEqual(self.finish(code).status_code, 400)
        self.assertEqual(Session.objects.count(), 1)

    def test_invalid_code_never_falls_back_to_unverified_signup(self):
        for code in ["", None, "12345", 123456, "123456\n", "１２３４５６", "012345"]:
            response = self.finish(code)
            self.assertEqual(response.status_code, 400)
            self.assertIn("code", response.json())
        self.assertFalse(Session.objects.exists() or User.objects.exists())
        self.assertFalse(EmailChallenge.objects.exists())

    def test_release_signup_supersedes_pending_code_without_verifying(self):
        self.assertEqual(self.client.post(START, PROFILE, format="json").status_code, 202)
        data = dict(PROFILE, privacy_version="2026-12-14", terms_version="2026-12-14")
        response = self.client.post(FINISH, data, format="json")
        self.assertEqual(response.status_code, 201, response.content)
        self.assertFalse(response.json()["user"]["email_verified"])
        self.assertFalse(SignupChallenge.objects.exists())
        self.assertEqual(flush_deliveries()["sent"], 1)
        code = re.search(r"\b[0-9]{8}\b", mail.outbox[0].body)[0]
        self.client.credentials(HTTP_AUTHORIZATION="Bearer " + response.json()["token"])
        confirm = self.client.post(
            AUTH + "email-verification/confirm/", {"code": code}, format="json"
        )
        self.assertEqual(confirm.status_code, 204)
        self.assertTrue(self.client.get(AUTH + "me/").json()["email_verified"])

    def test_cooldown_replacement_and_expiration(self):
        first = self.start()
        self.assertEqual(self.client.post(START, PROFILE, format="json").status_code, 429)
        self.assertEqual(len(mail.outbox), 1)
        SignupChallenge.objects.update(created_at=timezone.now() - timedelta(minutes=2))
        second = self.start()
        if first != second:
            self.assertEqual(self.finish(first).status_code, 400)
        SignupChallenge.objects.update(created_at=timezone.now() - timedelta(minutes=16))
        self.assertEqual(self.finish(second).status_code, 400)
        self.assertFalse(User.objects.exists())

    def test_attempt_limit(self):
        code = self.start()
        wrong = "111111" if code != "111111" else "000000"
        for _ in range(MAX_FAILURES):
            self.assertEqual(self.finish(wrong).status_code, 400)
        self.assertEqual(self.finish(code).status_code, 400)
        self.assertFalse(User.objects.exists())

    def test_mail_outage_and_retry(self):
        with self.settings(DELIVERY_PROVIDERS=set()):
            self.assertEqual(self.client.post(START, PROFILE, format="json").status_code, 503)
        self.assertEqual(self.client.post(START, PROFILE, format="json").status_code, 202)
        with patch("core.signup_verification.send_mail", side_effect=TimeoutError):
            self.assertEqual(flush_deliveries()["pending"], 1)
        self.assertFalse(mail.outbox)
        self.assertFalse(User.objects.exists())
        SignupChallenge.objects.update(due=timezone.now())
        self.assertEqual(flush_deliveries()["sent"], 1)
        self.assertEqual(flush_deliveries()["sent"], 0)
        code = re.search(r"\b[0-9]{6}\b", mail.outbox[0].body)[0]
        self.assertEqual(self.finish(code).status_code, 201)

    def test_replaced_and_expired_messages_are_not_sent(self):
        self.assertEqual(self.client.post(START, PROFILE, format="json").status_code, 202)
        SignupChallenge.objects.update(created_at=timezone.now() - timedelta(minutes=16))
        self.assertEqual(flush_deliveries()["sent"], 0)
        self.assertEqual(self.finish(self.start()).status_code, 201)
        self.assertEqual(len(mail.outbox), 1)
