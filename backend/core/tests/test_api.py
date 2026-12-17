import uuid
from datetime import timedelta
from unittest.mock import patch

from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from core.auth import digest
from core.models import Block, City, Notification, Session, Stay, Ticket, User, Vehicle
from core.snapshots import prepare, publish
from core.tasks import dispatch, refresh

API = "/api/v1/"
AUTH = API + "auth/"
CODE = "us-ny-syracuse"
CITY = API + "cities/" + CODE + "/"
PROFILE = {
    "email": "Synthetic@Example.invalid",
    "first_name": "Example",
    "last_name": "Person",
    "password": "Only-for-testing_7841",
}
CACHE = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}}


def fixture():
    return {
        "version": 1,
        "city": "Syracuse, NY",
        "timeZone": "America/New_York",
        "weeks": 4,
        "coverageStart": "2026-01-05",
        "coverageEnd": "2026-02-01",
        "generatedAt": "2026-02-02T08:00:00Z",
        "attribution": "Synthetic",
        "categories": ["Other"],
        "streets": [
            {
                "name": "Example St",
                "blocks": [
                    {
                        "block": 100,
                        "from": "A",
                        "to": "B",
                        "lines": [[-76.1, 43, -76.1, 43.01]],
                        "tickets": 6,
                        "cats": [[0, 5]],
                        "slots": [[0, 1], [1, 3], [167, 2]],
                    },
                    {"block": 200, "from": "B", "to": "C", "lines": [[-76.1, 43.01, -76.1, 43.02]]},
                ],
            }
        ],
    }


@override_settings(CACHES=CACHE)
class Accounts(APITestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)

    def test_signup_login_logout(self):
        result = self.client.post(AUTH + "signup/", PROFILE, format="json")
        self.assertEqual(result.status_code, 201, result.content)
        value = result.json()
        self.assertEqual(value["user"]["email"], PROFILE["email"].lower())
        self.assertNotIn("password", value["user"])
        self.assertTrue(User.objects.get().check_password(PROFILE["password"]))
        self.assertEqual(Session.objects.get().pk, digest(value["token"].encode()))
        self.assertEqual(self.client.get(AUTH + "me/").status_code, 401)
        self.client.credentials(HTTP_AUTHORIZATION="Bearer " + value["token"])
        self.assertEqual(
            self.client.get(AUTH + "me/").json(),
            value["user"] | {"expires_at": value["expires_at"]},
        )
        self.assertEqual(self.client.post(AUTH + "logout/").status_code, 204)
        self.assertEqual(self.client.get(AUTH + "me/").status_code, 401)
        self.client.credentials()
        result = self.client.post(
            AUTH + "login/", dict(PROFILE, email=PROFILE["email"].upper()), format="json"
        )
        self.assertEqual(result.status_code, 200, result.content)
        self.assertNotEqual(result.json()["token"], value["token"])
        self.client.credentials(HTTP_AUTHORIZATION="Bearer " + result.json()["token"])
        user = User.objects.get()
        user.set_password("Another synthetic passphrase")
        user.save()
        self.assertEqual(self.client.get(AUTH + "me/").status_code, 401)

    def test_required_fields_and_password_policy(self):
        for key in PROFILE:
            data = PROFILE.copy()
            del data[key]
            self.assertIn(key, self.client.post(AUTH + "signup/", data, format="json").json())
        for key, value in [("first_name", "  "), ("password", "1234"), ("email", "invalid")]:
            self.assertEqual(
                self.client.post(
                    AUTH + "signup/", PROFILE | {key: value}, format="json"
                ).status_code,
                400,
            )
        self.assertFalse(User.objects.exists())

    def test_duplicate_email_wrong_password_and_expiry(self):
        data = self.client.post(AUTH + "signup/", PROFILE, format="json").json()
        self.assertEqual(
            self.client.post(
                AUTH + "signup/", dict(PROFILE, email=PROFILE["email"].upper()), format="json"
            ).status_code,
            400,
        )
        self.assertEqual(
            self.client.post(
                AUTH + "login/", dict(PROFILE, password="incorrect"), format="json"
            ).status_code,
            401,
        )
        Session.objects.update(expires_at=timezone.now())
        self.client.credentials(HTTP_AUTHORIZATION="Bearer " + data["token"])
        self.assertEqual(self.client.get(AUTH + "me/").status_code, 401)

    def test_no_signup_privilege_escalation(self):
        result = self.client.post(
            AUTH + "signup/", dict(PROFILE, is_staff=True, is_superuser=True), format="json"
        )
        self.assertEqual(result.status_code, 201)
        user = User.objects.get()
        self.assertFalse(user.is_staff or user.is_superuser)
        self.assertIn("no-store", result["Cache-Control"])

    def test_throttle(self):
        for _ in range(10):
            self.client.post(AUTH + "login/", {}, format="json")
        self.assertEqual(self.client.post(AUTH + "login/", {}, format="json").status_code, 429)


@override_settings(CACHES=CACHE)
class CityTests(APITestCase):
    @classmethod
    def setUpTestData(cls):
        publish(CODE, prepare(CODE, fixture()))
        cls.key = Block.objects.get(number=100).key
        cls.url = CITY + "blocks/" + cls.key + "/activity/"
        cls.user = User.objects.create_user(**PROFILE)
        cls.other = User.objects.create_user(**dict(PROFILE, email="another@example.invalid"))

    def setUp(self):
        cache.clear()

        self.client.force_authenticate(self.user)

    def test_second_state_same_street_and_conditional_download(self):
        data = fixture() | {"city": "Example, CA", "timeZone": "America/Los_Angeles"}
        publish("us-ca-example", prepare("us-ca-example", data))
        self.assertEqual(self.client.get(API + "cities/").json()["count"], 2)
        self.assertEqual(City.objects.get(pk=CODE).summary["uncategorized"], 1)
        self.assertNotEqual(Block.objects.get(city_id="us-ca-example", number=100).key, self.key)
        result = self.client.get(CITY + "snapshot/")
        self.assertEqual(result.json(), fixture())
        self.assertEqual(
            self.client.get(CITY + "snapshot/", HTTP_IF_NONE_MATCH=result["ETag"]).status_code, 304
        )
        self.assertEqual(self.client.get(self.url.replace(CODE, "us-ca-example")).status_code, 404)

    def test_nearby(self):
        url = API + "streets/nearby/"
        point = dict(latitude=43.005, longitude=-76.1, radius_m=100)
        result = self.client.post(url, point, format="json")
        self.assertIn("no-store", result["Cache-Control"])
        self.assertEqual(result.json()["code"], CODE)
        blocks = result.json()["snapshot"]["streets"][0]["blocks"]
        self.assertEqual(len(blocks), 1)
        self.assertEqual(blocks[0]["key"], self.key)
        self.assertEqual(blocks[0]["slots"], [[0, 1], [1, 3], [167, 2]])
        self.assertEqual(blocks[0]["cats"], [[0, 5]])
        for changes in [dict(radius_m=2001), dict(latitude="NaN"), dict(longitude=185)]:
            self.assertEqual(self.client.post(url, point | changes, format="json").status_code, 400)
        self.assertIsNone(
            self.client.post(url, dict(latitude=40.71, longitude=-74), format="json").json()[
                "snapshot"
            ]
        )
        with patch("core.nearby.LIMIT", 1):
            self.assertTrue(
                self.client.post(url, dict(point, radius_m=1500), format="json").json()["truncated"]
            )

    def test_block_search(self):
        self.assertEqual(
            self.client.get(CITY + "blocks/", {"street": "exa"}).json()["results"][0]["key"],
            self.key,
        )
        self.assertEqual(
            self.client.get(CITY + "blocks/", {"street": "Not Here"}).json()["count"], 0
        )

    def test_nearest(self):
        coords = {"latitude": 43.005, "longitude": -76.1001}
        self.assertEqual(
            self.client.post(CITY + "nearest/", coords, format="json").json()["key"], self.key
        )
        self.assertEqual(
            self.client.post(
                CITY + "nearest/", dict(coords, latitude=40), format="json"
            ).status_code,
            404,
        )
        self.assertEqual(
            self.client.post(
                CITY + "nearest/", dict(coords, latitude=95), format="json"
            ).status_code,
            400,
        )

    def test_hour_windows(self):
        # Local Monday 00:00, then Sunday 23:00. Sunday is the last covered day.
        for start, hours, expected in [
            ("05:00", 2, 0.5),
            ("05:50", 1, 0.5),
            ("05:45", 1, 0.5),
            ("04:00", 2, 0.25),
            ("09:00", 1, 0),
        ]:
            result = self.client.get(
                self.url, {"start": "2026-02-02T" + start + ":00Z", "hours": hours}
            )
            self.assertEqual(result.json()["chance"], expected)
        self.assertEqual(
            self.client.get(self.url, {"start": "2026-02-02T05:50:00Z"}).json()["chance"], 0.25
        )
        self.assertEqual(
            self.client.get(self.url, {"start": "2026-02-02T05:50:00"}).status_code, 400
        )
        empty = self.url.replace(self.key, Block.objects.get(number=200).key)
        self.assertIsNone(self.client.get(empty).json()["chance"])
        City.objects.update(weeks=3)
        self.assertEqual(self.client.get(self.url).json()["level"], "insufficient_data")

    def test_reject_bad_import_before_publishing(self):
        for changes in [{"plate": "SYNTHETIC"}, {"slots": [[0, 16]]}, {"lines": [[0, 1]]}]:
            data = fixture()
            data["streets"][0]["blocks"][0].update(changes)
            with self.assertRaises(ValueError):
                publish(CODE, prepare(CODE, data))
        self.assertEqual(Block.objects.count(), 2)

    def test_parking_retained_and_private(self):
        self.client.force_authenticate(None)
        url = API + "parking/"
        data = dict(
            client_id=str(uuid.uuid4()),
            city=CODE,
            start="2026-01-02T03:00:00Z",
            hours=1,
            latitude=43,
            longitude=-76,
            location_source="blockCenter",
            block_key=self.key,
            consent=True,
        )
        self.assertEqual(self.client.post(url, data, format="json").status_code, 401)
        self.client.force_authenticate(self.user)
        for bad in [
            dict(consent=False),
            dict(hours=25),
            dict(left_at="2026-01-01T03:00:00Z"),
            dict(latitude=95),
        ]:
            self.assertEqual(self.client.post(url, data | bad, format="json").status_code, 400)
        self.assertEqual(self.client.post(url, data, format="json").status_code, 201)
        self.assertIsNone(Stay.objects.get().left_at)
        data.update(extend=True, hours=3)
        self.assertEqual(self.client.post(url, data, format="json").status_code, 200)
        self.assertEqual(Stay.objects.get().hours, 3)
        self.assertEqual(
            self.client.post(
                url, dict(data, left_at="2026-01-02T07:00:00Z"), format="json"
            ).status_code,
            200,
        )
        self.assertEqual(self.client.post(url, data, format="json").status_code, 200)
        self.assertEqual(self.client.post(url, dict(data, hours=2), format="json").status_code, 409)
        with patch("core.tasks.nightly_window", return_value=False):
            dispatch()
        self.assertIsNotNone(Stay.objects.get().left_at)
        self.client.force_authenticate(self.other)
        self.assertEqual(self.client.get(url).json()["count"], 0)
        self.assertEqual(self.client.post(url, data, format="json").status_code, 201)
        self.assertEqual(Stay.objects.count(), 2)

    @patch("core.tasks.time.sleep")
    def test_private_reconciliation_and_ownership(self, sleep):
        self.client.force_authenticate(self.user)
        url = API + "vehicles/"
        data = dict(city=CODE, plate="demo-123", state="NY", confirmed=True)
        self.assertEqual(
            self.client.post(url, dict(data, confirmed=False), format="json").status_code, 400
        )
        response = self.client.post(url, data, format="json")
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["plate"], "DEMO123")
        vehicle = Vehicle.objects.get()
        for amount in [30, 30, 0]:
            Vehicle.objects.update(next_check=timezone.now())
            with (
                patch("core.tasks.nightly_window", return_value=False),
                patch("core.tasks.refresh.apply_async") as send,
            ):
                dispatch()
                dispatch()
                send.assert_called_once()
                args = send.call_args.kwargs["args"]
                self.assertNotIn("DEMO123", str(args))
            with patch.dict(
                "core.tasks.CHECKERS",
                {
                    CODE: lambda _plate, state=None, amount=amount: [
                        {"ticket_number": "SYN1", "balance": amount}
                    ]
                },
            ):
                refresh(*args)
                refresh(*args)
        vehicle.refresh_from_db()
        self.assertEqual(vehicle.next_check - vehicle.last_success, timedelta(hours=1))
        self.assertEqual(Notification.objects.count(), 2)
        self.assertEqual(Ticket.objects.get().details["balance"], 0)
        read = API + f"notifications/{Notification.objects.first().id}/read/"
        self.assertEqual(self.client.post(read).status_code, 200)
        self.client.force_authenticate(self.other)
        for path in ["tickets/", "vehicles/", "notifications/"]:
            self.assertEqual(self.client.get(API + path).json()["count"], 0)
        self.assertEqual(self.client.post(read).status_code, 404)
        self.assertEqual(self.client.delete(url + str(vehicle.id) + "/").status_code, 404)
        self.client.force_authenticate(self.user)
        self.assertEqual(self.client.delete(url + str(vehicle.id) + "/").status_code, 204)
        self.assertFalse(Ticket.objects.exists())
