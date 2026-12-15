import json
import uuid
from datetime import timedelta
from unittest.mock import patch

from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.archive import merge_feed
from core.models import (
    City,
    Delivery,
    Notification,
    PasswordChallenge,
    PublicViolation,
    PushDevice,
    Session,
    Stay,
    Ticket,
    User,
    Vehicle,
)
from core.providers import syracuse

from .test_api import AUTH, CACHE, PROFILE

DELETE = AUTH + "delete-account/"
PASSWORD = {"current_password": PROFILE["password"]}


@override_settings(CACHES=CACHE, DELIVERY_PROVIDERS=frozenset())
class AccountDeletion(APITestCase):
    def setUp(self):
        cache.clear()
        result = self.client.post(AUTH + "signup/", PROFILE, format="json")
        self.user = User.objects.get()
        self.client.credentials(HTTP_AUTHORIZATION="Bearer " + result.json()["token"])
        self.other = User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))
        now = timezone.now()
        self.city = City.objects.create(
            code="test-city",
            name="Example",
            state="NY",
            timezone="UTC",
            coverage_start=now.date(),
            coverage_end=now.date(),
            weeks=1,
            generated_at=now,
            revision="1",
            snapshot=b"",
            summary={},
        )
        for owner in [self.user, self.other]:
            Stay.objects.create(
                city=self.city,
                user=owner,
                client_id=uuid.uuid4(),
                start=now,
                hours=2,
                latitude=43,
                longitude=-76,
                location_source="gps",
            )

    def test_removes_only_callers_private_data(self):
        self.client.post(AUTH + "login/", PROFILE, format="json")
        self.assertEqual(Session.objects.count(), 2)
        device = PushDevice.objects.create(
            session=Session.objects.first(), token="test", platform="ios"
        )
        PasswordChallenge.objects.create(
            user=self.user,
            expires_at=timezone.now() + timedelta(minutes=10),
            password_tag=self.user.get_session_auth_hash(),
        )
        car = Vehicle.objects.create(city=self.city, user=self.user, plate="TEST", state="NY")
        ticket = Ticket.objects.create(vehicle=car, number="101", details={})
        notice = Notification.objects.create(ticket=ticket, event="new")
        Delivery.objects.create(user=self.user, notification=notice, device=device, event="ticket")
        # The archive assigns a global violation key before routing a record to its partition.
        feature = {"attributes": {"ticket_number": "101", "issued_date": None, "status": "Issued"}}
        merge_feed(self.city, syracuse, [json.dumps(feature)])
        public = PublicViolation.objects.get(city=self.city, ticket_number=ticket.number)
        result = self.client.post(DELETE, dict(PASSWORD, user_id=self.other.pk), format="json")
        self.assertEqual(result.status_code, 204)
        self.assertIn("no-store", result["Cache-Control"])
        self.assertEqual(User.objects.get(), self.other)
        self.assertEqual(Stay.objects.get().user, self.other)
        public.refresh_from_db()
        self.assertEqual(public.feature, feature)
        for model in (
            Session,
            PasswordChallenge,
            Vehicle,
            Ticket,
            Notification,
            PushDevice,
            Delivery,
        ):
            self.assertFalse(model.objects.exists(), model)
        self.assertEqual(self.client.get(AUTH + "me/").status_code, 401)
        self.assertEqual(self.client.post(DELETE, PASSWORD, format="json").status_code, 401)
        self.assertEqual(self.client.post(AUTH + "login/", PROFILE, format="json").status_code, 401)

    def test_wrong_password_or_missing_credentials_cannot_delete(self):
        for fields in ({}, {"current_password": "wrong"}):
            result = self.client.post(DELETE, fields, format="json")
            self.assertEqual(result.status_code, 400)
            self.assertIn("current_password", result.json())
        self.assertEqual(self.client.get(AUTH + "me/").status_code, 200)
        self.client.credentials()
        self.assertEqual(self.client.post(DELETE, PASSWORD, format="json").status_code, 401)
        self.assertEqual(User.objects.count(), 2)
        self.assertEqual(Stay.objects.count(), 2)

    def test_failure_rolls_back_removal_of_protected_stays(self):
        with patch.object(User, "delete", side_effect=RuntimeError("synthetic failure")):
            with self.assertRaises(RuntimeError):
                self.client.post(DELETE, PASSWORD, format="json")
        self.assertEqual(Stay.objects.count(), 2)
        self.assertEqual(self.client.get(AUTH + "me/").status_code, 200)
