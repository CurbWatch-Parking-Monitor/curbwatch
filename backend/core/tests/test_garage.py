import uuid
from datetime import timedelta
from unittest.mock import patch

from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APIClient, APITestCase

from core.models import (
    Delivery,
    Notification,
    PlateActivity,
    PushDevice,
    Session,
    Ticket,
    User,
    Vehicle,
)
from core.providers import buffalo, montgomery, new_york_city, washington_dc
from core.snapshots import prepare, publish
from core.tasks import dispatch, reconcile

from .test_api import API, CACHE, CODE, PROFILE, fixture

URL = API + "vehicles/garage/"
DATA = {"plate": "00-test", "state": "NY", "license_type": "COM", "confirmed": True}


@override_settings(CACHES=CACHE)
class TourPreferencesTests(APITestCase):
    url = API + "account-data/"

    def setUp(self):
        cache.clear()
        self.client.force_authenticate(User.objects.create_user(**PROFILE))

    def test_merge_retries_and_late_arrivals_without_overwriting_settings(self):
        for update in [
            {"classic": True, "tourTips": ["vehicles", "discover"]},
            {"tourTips": ["search", "vehicles"]},
            {"tourTips": ["search"]},
            {"tourTips": []},
        ]:
            self.assertEqual(self.client.put(self.url, update, format="json").status_code, 200)
        self.assertEqual(
            self.client.get(self.url).json()["profile"],
            {"classic": True, "tourTips": ["discover", "search", "vehicles"]},
        )
        self.client.force_authenticate(
            User.objects.create_user(**dict(PROFILE, email="another@example.invalid"))
        )
        self.assertNotIn("tourTips", self.client.get(self.url).json()["profile"])

    def test_only_known_tips_are_accepted(self):
        for tips in [["unknown"], ["risk"] * 8, "all"]:
            response = self.client.put(self.url, {"tourTips": tips}, format="json")
            self.assertEqual(response.status_code, 400)


@override_settings(CACHES=CACHE)
class GarageTests(APITestCase):
    @classmethod
    def setUpTestData(cls):
        cls.user = User.objects.create_user(**PROFILE)
        for code, name in [
            (CODE, "Syracuse, NY"),
            (buffalo.CODE, "Buffalo, NY"),
            (montgomery.CODE, "Montgomery County, MD"),
            (washington_dc.CODE, "Washington, DC"),
            (new_york_city.CODE, "New York City, NY"),
        ]:
            publish(code, prepare(code, dict(fixture(), city=name)))

    def setUp(self):
        cache.clear()
        self.client.force_authenticate(self.user)

    @patch("core.providers.ticket_diagnostics.sentry_sdk.get_client")
    @patch("core.providers.ticket_diagnostics.sentry_sdk.is_initialized", return_value=True)
    def test_new_colorado_plate_alerts_once_after_commit(self, initialized, client):
        capture = client.return_value.capture_event
        data = DATA | {"state": "CO"}
        with self.captureOnCommitCallbacks(execute=True):
            result = self.client.post(URL, data, format="json")
            self.assertEqual(result.status_code, 200)
            self.assertGreater(len(result.json()), 1)
            capture.assert_not_called()
        capture.assert_called_once()
        self.assertEqual(capture.call_args.args[0]["tags"]["signal"], "CO_PLATE_ADDED")
        with self.captureOnCommitCallbacks(execute=True):
            self.assertEqual(self.client.post(URL, data, format="json").status_code, 200)
            self.assertEqual(
                self.client.post(URL, DATA | {"plate": "OTHER"}, format="json").status_code, 200
            )
            # A garage conflict rolls back a new registration.
            self.assertEqual(
                self.client.post(URL, data | {"plate": "OTHER"}, format="json").status_code, 400
            )
        capture.assert_called_once()
        self.assertFalse(Notification.objects.exists())

    @patch("core.providers.ticket_diagnostics.sentry_sdk.is_initialized", return_value=False)
    def test_colorado_single_city_local_alert(self, initialized):
        data = {"city": CODE, "state": "CO", "plate": "EXAMPLE", "confirmed": True}
        with (
            self.assertLogs("core.providers.ticket_diagnostics", "WARNING") as logs,
            self.captureOnCommitCallbacks(execute=True),
        ):
            response = self.client.post(API + "vehicles/", data, format="json")
            self.assertEqual(response.status_code, 201)
            self.assertEqual(
                self.client.post(
                    URL, DATA | {"state": "CO", "plate": "EXAMPLE"}, format="json"
                ).status_code,
                200,
            )
        self.assertEqual([r.getMessage() for r in logs.records], ["CO_PLATE_ADDED"])

    def test_save_reuses_existing_and_dispatches_each_once(self):
        existing = Vehicle.objects.create(user=self.user, city_id=CODE, plate="00TEST", state="NY")
        ticket = Ticket.objects.create(vehicle=existing, number="TEST", details={})
        first = self.client.post(URL, DATA, format="json")
        self.assertEqual(first.status_code, 200, first.content)
        self.assertTrue(all(r["notifications_enabled"] for r in first.json()))
        self.assertEqual(
            {r["city"]: r["license_type"] for r in first.json()},
            {
                CODE: "",
                buffalo.CODE: "",
                montgomery.CODE: "",
                washington_dc.CODE: "",
                new_york_city.CODE: "COM",
            },
        )
        self.assertEqual(self.client.post(URL, DATA, format="json").json(), first.json())
        self.assertEqual(Vehicle.objects.count(), 5)
        self.assertEqual(Ticket.objects.get().id, ticket.id)
        with (
            patch("core.tasks.nightly_window", return_value=False),
            patch("core.tasks.refresh.apply_async") as send,
        ):
            dispatch()
            dispatch()
            self.assertEqual(send.call_count, 5)
        self.assertEqual(
            {c.kwargs["args"][1] for c in send.call_args_list}, {r["id"] for r in first.json()}
        )

    def test_stop_registration_covers_all_cities_and_types_only_for_this_owner_and_state(self):
        vehicles = self.client.post(URL, DATA, format="json").json()
        Vehicle.objects.create(
            user=self.user,
            plate="00TEST",
            state="NY",
            city_id=new_york_city.CODE,
            license_type="PAS",
        )
        rows = Vehicle.objects.filter(user=self.user, plate="00TEST", state="NY")
        self.assertEqual(rows.count(), 6)
        for vehicle in rows:
            Ticket.objects.create(vehicle=vehicle, number="TEST", details={})
        other = User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))
        for owner, state, plate in [
            (other, "NY", "00TEST"),
            (self.user, "PA", "00TEST"),
            (self.user, "NY", "01TEST"),
        ]:
            Vehicle.objects.create(user=owner, city_id=CODE, plate=plate, state=state)
        path = URL + vehicles[0]["id"] + "/"
        self.client.force_authenticate(other)
        self.assertEqual(self.client.delete(path).status_code, 404)
        self.assertEqual(rows.count(), 6)
        self.client.force_authenticate(self.user)
        self.assertEqual(self.client.delete(path).status_code, 204)
        self.assertFalse(rows.all().exists())
        self.assertFalse(Ticket.objects.exists())
        self.assertEqual(Vehicle.objects.count(), 3)
        self.assertEqual(self.client.delete(path).status_code, 404)
        self.assertEqual(PlateActivity.objects.filter(kind=PlateActivity.Kind.STOP).count(), 1)

    def test_mute_is_per_owner_plate_and_state_and_survives_reenrollment(self):
        other = User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))
        for owner, state, plate in [
            (other, "NY", "00TEST"),
            (self.user, "PA", "00TEST"),
            (self.user, "NY", "01TEST"),
        ]:
            Vehicle.objects.create(user=owner, city_id=CODE, plate=plate, state=state)
        with patch(
            "core.private.monitoring_cities",
            return_value=[CODE, buffalo.CODE, new_york_city.CODE, montgomery.CODE],
        ):
            response = self.client.post(URL, DATA | {"notifications_enabled": False}, format="json")
        self.assertEqual(len(response.json()), 4)
        self.assertFalse(any(v["notifications_enabled"] for v in response.json()))
        # Older clients omit the flag. A newly installed city inherits the same preference.
        vehicles = self.client.post(URL, DATA, format="json").json()
        self.assertEqual(len(vehicles), 5)
        self.assertFalse(any(v["notifications_enabled"] for v in vehicles))
        url = API + "vehicles/" + vehicles[0]["id"] + "/"
        self.assertEqual(self.client.patch(url, {}, format="json").status_code, 400)
        enable = {"notifications_enabled": True}
        self.client.force_authenticate(other)
        self.assertEqual(self.client.patch(url, enable, format="json").status_code, 404)
        self.assertEqual(Vehicle.objects.filter(notifications_enabled=True).count(), 3)
        self.client.force_authenticate(self.user)
        self.assertEqual(self.client.patch(url, enable, format="json").json(), enable)
        self.assertFalse(Vehicle.objects.filter(notifications_enabled=False).exists())

    @override_settings(DELIVERY_PROVIDERS={"mail"}, PUSH_PLATFORMS=["ios"])
    def test_mute_cancels_queued_alerts_and_keeps_collecting_tickets(self):
        session = Session.objects.create(
            user=self.user, digest="test", expires_at=timezone.now() + timedelta(days=1)
        )
        PushDevice.objects.create(session=session, platform="ios", token="AB" * 32)
        self.client.post(URL, DATA, format="json")
        vehicle = Vehicle.objects.get(city_id=CODE)
        url = API + "vehicles/" + str(Vehicle.objects.get(city_id=washington_dc.CODE).id) + "/"
        vehicle.last_success = timezone.now()
        vehicle.save()
        row = {"ticket_number": "TEST", "status": "Open"}
        reconcile(vehicle, [row])
        self.assertEqual(Delivery.objects.filter(state="pending").count(), 2)
        self.assertEqual(
            self.client.patch(url, {"notifications_enabled": False}, format="json").status_code, 200
        )
        self.assertEqual(Delivery.objects.filter(state="cancelled").count(), 2)
        vehicle.refresh_from_db()
        changed = [dict(row, status="Paid"), dict(row, ticket_number="NEW")]
        reconcile(vehicle, changed)
        self.assertEqual(Ticket.objects.count(), 2)
        self.assertEqual(Ticket.objects.get(number="TEST").details["status"], "Paid")
        self.assertEqual(Notification.objects.count(), 1)
        self.assertEqual(Delivery.objects.count(), 2)
        self.client.patch(url, {"notifications_enabled": True}, format="json")
        vehicle.refresh_from_db()
        reconcile(vehicle, changed)
        self.assertFalse(Delivery.objects.filter(state="pending").exists())
        reconcile(vehicle, [dict(row, ticket_number="LATER")])
        self.assertEqual(Notification.objects.count(), 2)
        self.assertEqual(Delivery.objects.filter(state="pending").count(), 2)

    def test_invalid_save_is_atomic(self):
        for fields in [
            dict(confirmed=False),
            dict(confirmed="true"),
            dict(state="XX"),
            dict(plate="UNKNOWN"),
            dict(license_type="ZZZ"),
            dict(notifications_enabled="invalid"),
        ]:
            self.assertEqual(self.client.post(URL, DATA | fields, format="json").status_code, 400)
        self.assertEqual(
            self.client.post(
                URL, {k: v for k, v in DATA.items() if k != "license_type"}, format="json"
            ).status_code,
            400,
        )
        self.assertFalse(Vehicle.objects.exists())

    def test_document_versions_and_device_scope(self):
        client = APIClient()
        body = dict(PROFILE, privacy_version="2026-12-14", terms_version="2026-12-14")
        login = API + "auth/login/"
        auth = client.post(login, body, format="json")
        client.credentials(HTTP_AUTHORIZATION="Bearer " + auth.json()["token"])
        session = Session.objects.get(user=self.user)
        PushDevice.objects.create(session=session, platform="ios", token="synthetic")
        result = client.get(API + "account-data/").json()
        assert result["profile"]["acceptance"]["privacy"] == body["privacy_version"]
        assert result["profile"]["acceptance"]["terms"] == body["terms_version"]
        assert result["profile"]["acceptance"]["date"]
        assert result["pushRegistered"]
        auth = client.post(login, PROFILE, format="json")
        client.credentials(HTTP_AUTHORIZATION="Bearer " + auth.json()["token"])
        assert not client.get(API + "account-data/").json()["pushRegistered"]

    def test_browser_owner_and_guest(self):
        client = APIClient(enforce_csrf_checks=True)
        self.assertEqual(client.post(URL, DATA, format="json").status_code, 401)
        web = API + "web/"
        client.get(web + "bootstrap/", secure=True)

        def write(path, body, owner, method=client.post):
            return method(
                web + path,
                body,
                format="json",
                secure=True,
                HTTP_ORIGIN="https://testserver",
                HTTP_X_CSRFTOKEN=client.cookies["csrftoken"].value,
                HTTP_X_CURBWATCH_OWNER=str(owner),
            )

        other = write("auth/signup/", dict(PROFILE, email="garage@example.invalid"), 0).json()[
            "user"
        ]["id"]
        self.assertEqual(write("vehicles/garage/", DATA, self.user.pk).status_code, 403)
        self.assertFalse(Vehicle.objects.exists())
        self.assertEqual(write("vehicles/garage/", DATA, other).status_code, 200)
        self.assertEqual(self.client.get(API + "vehicles/").json()["count"], 0)
        self.assertEqual(Vehicle.objects.filter(user_id=other).count(), 5)
        path = f"vehicles/{Vehicle.objects.first().pk}/"
        mute = {"notifications_enabled": False}
        self.assertEqual(write(path, mute, self.user.pk, client.patch).status_code, 403)
        self.assertEqual(write(path, mute, other, client.patch).json(), mute)
        self.assertFalse(Vehicle.objects.filter(notifications_enabled=True).exists())

        stop = f"vehicles/garage/{Vehicle.objects.first().pk}/"
        self.assertEqual(write(stop, {}, self.user.pk, client.delete).status_code, 403)
        self.assertEqual(write(stop, {}, other, client.delete).status_code, 204)
        self.assertFalse(Vehicle.objects.exists())

    def test_database_garage_restore_edit_remove_and_isolation(self):
        url = API + "account-data/"
        car = {
            "name": "Blue",
            "tickets": [
                {
                    "ticket_number": "1234",
                    "description": "Demo",
                    "status": "Open",
                    "fine_cents": 500,
                    "balance_cents": 500,
                }
            ],
        }
        create = dict(DATA, car=car, importing=True)
        for _ in range(2):
            assert self.client.post(URL, create, format="json").status_code == 200
        assert not Ticket.objects.exists()
        assert Vehicle.objects.count() == 5
        assert (
            self.client.put(url, {"avatar": "javascript:alert(1)"}, format="json").status_code
            == 400
        )
        for part in [{"name": "Driver", "avatar": "ticket"}, {"remind": True}]:
            assert self.client.put(url, part, format="json").status_code == 200
        result = self.client.get(url).json()
        assert result["profile"] == {"name": "Driver", "avatar": "ticket", "remind": True}
        (saved,) = result["cars"]
        assert saved["tickets"] == car["tickets"]
        assert saved["name"] == "Blue"
        detail = API + "garage-cars/" + saved["id"] + "/"
        edit = dict(saved, name="Changed")
        assert self.client.put(detail, edit, format="json").status_code == 200
        assert self.client.put(detail, edit, format="json").status_code == 409
        assert self.client.post(URL, create, format="json").status_code == 400
        assert self.client.post(URL, dict(DATA, state="CA"), format="json").status_code == 400
        assert Vehicle.objects.count() == 5
        self.client.force_authenticate(
            User.objects.create_user(**(PROFILE | {"email": "another@example.invalid"}))
        )
        assert self.client.get(url).json() == {
            "profile": {},
            "cars": [],
            "current": None,
            "pushRegistered": False,
        }
        assert self.client.put(detail, edit, format="json").status_code == 404
        assert self.client.delete(detail + "?revision=2").status_code == 404
        self.client.force_authenticate(self.user)
        assert self.client.delete(detail + "?revision=1").status_code == 409
        assert self.client.delete(detail + "?revision=2").status_code == 204
        assert self.client.get(url).json()["cars"] == []
        assert Vehicle.objects.count() == 5

    def test_current_stay_switch_and_departure(self):
        url = API + "parking/"
        data = dict(
            client_id=str(uuid.uuid4()),
            city=CODE,
            start="2026-01-02T03:00:00Z",
            hours=1,
            latitude=43,
            longitude=-76,
            location_source="gps",
            consent=True,
            current=True,
            display={"street": "Example"},
        )

        def get():
            return self.client.get(API + "account-data/").json()["current"]

        self.assertEqual(self.client.post(url, data, format="json").status_code, 201)
        assert get()["client_id"] == data["client_id"]
        other = dict(data, client_id=str(uuid.uuid4()))
        assert self.client.post(url, other, format="json").status_code == 409
        other["replaces"] = data["client_id"]
        for status in (201, 200):
            assert self.client.post(url, other, format="json").status_code == status
        assert get()["display"]["street"] == "Example"
        assert (
            self.client.post(
                url, dict(other, current=False, left_at="2026-01-02T03:10:00Z"), format="json"
            ).status_code
            == 200
        )
        assert get() is None
        assert self.client.post(url, data, format="json").status_code == 409
        assert self.client.get(url).json()["count"] == 2
