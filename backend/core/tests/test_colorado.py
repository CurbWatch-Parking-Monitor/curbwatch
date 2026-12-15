"""Synthetic public form and signed-in driver tests. Never contact the court."""

from unittest.mock import patch

import httpx
from django.core.cache import cache
from django.test import SimpleTestCase, override_settings
from rest_framework.test import APITestCase

from core.models import Ticket, User, Vehicle
from core.providers import colorado_springs as court
from core.providers.syracuse_portal import PortalError
from core.snapshots import prepare, publish

from .test_api import API, CACHE, CODE, PROFILE, fixture


def page(selected=True, plate="", message=""):
    return httpx.Response(
        200,
        text=f"""
        <form action="{court.ACTION}">
        <input type="hidden" name="__VIEWSTATE" value="state">
        <input type="hidden" name="__EVENTVALIDATION" value="validation">
        <select name="{court.TYPE}"><option value="3" {"selected" if selected else ""}>License Plate</option></select>
        <input name="{court.FIELD}" value="{plate}">
        <input type="submit" name="{court.SEARCH}" value="Search">
        <span id="ctnBody_JurisCOCOColoradoSpringsMunicipalCourtUserControlsRecordSearch_lblMessage"><font>{message}</font></span>
        </form>""",
        headers={"Content-Type": "text/html"},
    )


class ColoradoForms(SimpleTestCase):
    def run_search(self, result):
        with patch.object(court.httpx, "Client") as factory:
            client = factory.return_value.__enter__.return_value
            client.get.return_value = page(False)
            client.post.side_effect = [page(), result]
            status = court.lookup("TEST")
            client.get.assert_called_once_with(court.URL)
            first, second = client.post.call_args_list
            self.assertEqual(first.kwargs["data"]["__EVENTTARGET"], court.TYPE)
            self.assertEqual(first.kwargs["data"][court.FIELD], "")
            self.assertEqual(second.args, (court.URL,))
            self.assertEqual(second.kwargs["data"][court.FIELD], "TEST")
            self.assertEqual(second.kwargs["data"][court.SEARCH], "Search")
            return status

    def test_only_accept_verified_no_match(self):
        self.assertEqual(self.run_search(page(True, "TEST", court.EMPTY)), "no_payable_records")
        for result in [
            page(False, "TEST", court.EMPTY),
            page(True, "OTHER", court.EMPTY),
            page(True, "TEST", "Private court case details"),
            page(True, "TEST", ""),
        ]:
            self.assertEqual(self.run_search(result), "review_required")
        for response in [
            httpx.Response(302),
            httpx.Response(200, html=court.EMPTY),
            httpx.ReadTimeout("timeout"),
        ]:
            with self.assertRaises(PortalError):
                self.run_search(response)

    def test_must_select_plate_before_sending_it(self):
        with patch.object(court.httpx, "Client") as factory:
            client = factory.return_value.__enter__.return_value
            client.get.return_value = page(False)
            client.post.return_value = page(False)
            with self.assertRaises(PortalError):
                court.lookup("TEST")
            self.assertEqual(client.post.call_count, 1)
            self.assertNotIn("TEST", client.post.call_args.kwargs["data"].values())

    def test_streets_cannot_include_ticket_or_sweeping_data(self):
        data = fixture() | dict(
            version=4, weeks=0, categories=[], city="Boulder, CO", timeZone="America/Denver"
        )
        blocks = data["streets"][0]["blocks"]
        blocks.pop(0)
        values, _ = prepare("us-co-boulder", data)
        self.assertEqual(values["summary"]["granularity"], "streets")
        for extra in [
            dict(tickets=0),
            dict(sweeping="Monday"),
            dict(weekdays=[0] * 7),
            dict(slots=[]),
        ]:
            with self.assertRaises(ValueError):
                prepare(
                    "us-co-boulder",
                    data | {"streets": [dict(name="A", blocks=[blocks[0] | extra])]},
                )


@override_settings(CACHES=CACHE)
class SpringsLookup(APITestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        publish(CODE, prepare(CODE, fixture()))
        self.owner = User.objects.create_user(**PROFILE)
        self.vehicle = Vehicle.objects.create(
            user=self.owner, city_id=CODE, state="CO", plate="TEST"
        )
        self.path = f"{API}vehicles/{self.vehicle.pk}/colorado-springs/"

    @patch.object(court, "lookup", return_value="review_required")
    def test_throttle_per_owner(self, lookup):
        self.client.force_authenticate(self.owner)
        for _ in range(10):
            response = self.client.post(self.path, {"confirmed": True}, format="json")
            self.assertEqual(response.status_code, 200)
        response = self.client.post(self.path, {"confirmed": True}, format="json")
        self.assertEqual(response.status_code, 429)
        self.assertEqual(lookup.call_count, 10)

    @patch.object(court, "lookup", return_value="no_payable_records")
    def test_consent_account_and_no_persistence(self, lookup):
        def check(body):
            return self.client.post(self.path, body, format="json")

        self.assertEqual(check({"confirmed": True}).status_code, 401)
        self.client.force_authenticate(
            User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))
        )
        self.assertEqual(check({"confirmed": True}).status_code, 404)
        self.client.force_authenticate(self.owner)
        for body in [{}, {"confirmed": False}, {"confirmed": "true"}]:
            self.assertEqual(check(body).status_code, 400)
        lookup.assert_not_called()
        result = check({"confirmed": True, "plate": "OTHER"})
        self.assertEqual(result.json(), {"result": "no_payable_records"})
        self.assertIn("no-store", result["Cache-Control"])
        lookup.assert_called_once_with("TEST")
        lookup.side_effect = PortalError("sensitive")
        failure = check({"confirmed": True})
        self.assertEqual(failure.status_code, 503)
        self.assertNotIn("sensitive", str(failure.json()))
        self.assertFalse(Ticket.objects.exists())
        self.vehicle.refresh_from_db()
        self.assertIsNone(self.vehicle.last_success)
