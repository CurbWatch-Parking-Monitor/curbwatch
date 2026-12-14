from unittest.mock import patch

from django.core.cache import cache
from django.test import override_settings
from rest_framework.test import APIClient, APITestCase

from core.models import Ticket, User, Vehicle
from core.providers import new_york_city, washington_dc
from core.snapshots import prepare, publish
from core.tasks import dispatch

from .test_api import API, CACHE, CODE, PROFILE, fixture

URL = API + "vehicles/garage/"
DATA = {"plate": "00-test", "state": "NY", "license_type": "COM", "confirmed": True}


@override_settings(
    CACHES=CACHE,
    SYNC_PUBLIC=False,
    ENABLE_CHECKS=True,
    ENABLE_DC_CHECKS=True,
    ENABLE_NYC_CHECKS=True,
)
class GarageTests(APITestCase):
    @classmethod
    def setUpTestData(cls):
        cls.user = User.objects.create_user(**PROFILE)
        for code, name in [
            (CODE, "Syracuse, NY"),
            (washington_dc.CODE, "Washington, DC"),
            (new_york_city.CODE, "New York City, NY"),
        ]:
            publish(code, prepare(code, dict(fixture(), city=name)))

    def setUp(self):
        cache.clear()
        self.client.force_authenticate(self.user)

    def test_save_reuses_existing_and_dispatches_each_once(self):
        existing = Vehicle.objects.create(user=self.user, city_id=CODE, plate="00TEST", state="NY")
        ticket = Ticket.objects.create(vehicle=existing, number="TEST", details={})
        first = self.client.post(URL, DATA, format="json")
        self.assertEqual(first.status_code, 200, first.content)
        self.assertEqual(
            {r["city"]: r["license_type"] for r in first.json()},
            {CODE: "", washington_dc.CODE: "", new_york_city.CODE: "COM"},
        )
        self.assertEqual(self.client.post(URL, DATA, format="json").json(), first.json())
        self.assertEqual(Vehicle.objects.count(), 3)
        self.assertEqual(Ticket.objects.get().id, ticket.id)
        with patch("core.tasks.refresh.apply_async") as send:
            dispatch()
            dispatch()
            self.assertEqual(send.call_count, 3)
        self.assertEqual(
            {c.kwargs["args"][1] for c in send.call_args_list}, {r["id"] for r in first.json()}
        )

    def test_invalid_save_is_atomic(self):
        for fields in [
            dict(confirmed=False),
            dict(confirmed="true"),
            dict(state="XX"),
            dict(plate="UNKNOWN"),
            dict(license_type="ZZZ"),
        ]:
            self.assertEqual(self.client.post(URL, DATA | fields, format="json").status_code, 400)
        self.assertEqual(
            self.client.post(
                URL, {k: v for k, v in DATA.items() if k != "license_type"}, format="json"
            ).status_code,
            400,
        )
        self.assertFalse(Vehicle.objects.exists())

    def test_respects_disabled_cities(self):
        with self.settings(ENABLE_CHECKS=False):
            self.assertEqual(self.client.post(URL, DATA, format="json").status_code, 400)
            self.assertFalse(Vehicle.objects.exists())
        with self.settings(ENABLE_NYC_CHECKS=False, ENABLE_DC_CHECKS=False):
            self.assertEqual(self.client.post(URL, DATA, format="json").status_code, 200)
            self.assertEqual(Vehicle.objects.get().city_id, CODE)

    def test_browser_owner_and_guest(self):
        client = APIClient(enforce_csrf_checks=True)
        self.assertEqual(client.post(URL, DATA, format="json").status_code, 401)
        web = API + "web/"
        client.get(web + "bootstrap/", secure=True)

        def post(path, body, owner):
            return client.post(
                web + path,
                body,
                format="json",
                secure=True,
                HTTP_ORIGIN="https://testserver",
                HTTP_X_CSRFTOKEN=client.cookies["csrftoken"].value,
                HTTP_X_CURBWATCH_OWNER=str(owner),
            )

        other = post("auth/signup/", dict(PROFILE, email="garage@example.invalid"), 0).json()[
            "user"
        ]["id"]
        self.assertEqual(post("vehicles/garage/", DATA, self.user.pk).status_code, 403)
        self.assertFalse(Vehicle.objects.exists())
        self.assertEqual(post("vehicles/garage/", DATA, other).status_code, 200)
        self.assertEqual(self.client.get(API + "vehicles/").json()["count"], 0)
        self.assertEqual(Vehicle.objects.filter(user_id=other).count(), 3)
