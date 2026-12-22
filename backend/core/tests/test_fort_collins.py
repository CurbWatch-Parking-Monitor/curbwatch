from unittest.mock import patch
from urllib.parse import parse_qs

import httpx
from django.core.cache import cache
from django.test import SimpleTestCase, override_settings
from rest_framework.test import APITestCase

from core.models import Ticket, User, Vehicle
from core.providers import fort_collins as fc
from core.providers.syracuse_portal import PortalError
from core.providers.ticket_diagnostics import FORT_COLLINS_REVIEW
from core.snapshots import prepare, publish

from .test_api import API, CACHE, CODE, PROFILE, fixture

FORM = """
<title>City of Fort Collins - Parking Portal</title>
<form method="post" action="/Account/Citations/Search">
<input type="hidden" name="__RequestVerificationToken" value="fresh">
<input name="CitationNumber"><input name="PlateNumber" value="">
<select name="StateId"><option value="6">COLORADO</option>
<option value="812" selected>NEW YORK</option></select>
<button>Search Citations</button></form>
"""
NO_MATCH = (
    FORM.replace('value=""', 'value="TEST"').replace("Parking Portal", "Search")
    + """
<div class="alert alert-danger"><div class="validation-summary-errors">
<ul><li>The plate number you entered does not match any vehicles in the system.&nbsp;
This could be due to an&nbsp;entry error (please try again.) Do not enter any spaces in
the license plate number, and be sure to specify the correct STATE. You may also try
searching by entering a citation number. If you received a citation recently, it is
possible it has not yet been entered into the system. Please try again on the next
business day.</li></ul></div></div>
"""
)


class FortCollinsFormTests(SimpleTestCase):
    def search(self, form=FORM, result=NO_MATCH):
        def respond(request):
            headers = {"content-type": "text/html"}
            if request.method == "GET":
                self.assertEqual(str(request.url), fc.PORTAL)
                headers["set-cookie"] = "form=fictional; Secure"
                return httpx.Response(200, text=form, headers=headers)
            self.assertEqual(str(request.url), fc.SITE + fc.SEARCH)
            self.assertEqual(request.method, "POST")
            self.assertEqual(request.headers["cookie"], "form=fictional")
            self.assertEqual(request.headers["referer"], fc.PORTAL)
            self.assertEqual(
                parse_qs(request.content.decode(), keep_blank_values=True),
                {
                    "__RequestVerificationToken": ["fresh"],
                    "PlateNumber": ["TEST"],
                    "StateId": ["812"],
                    "CitationNumber": [""],
                },
            )
            if isinstance(result, Exception):
                raise result
            if isinstance(result, httpx.Response):
                return result
            return httpx.Response(200, text=result, headers=headers)

        client = httpx.Client(transport=httpx.MockTransport(respond))
        with patch.object(fc.httpx, "Client", return_value=client):
            return fc.lookup("TEST", "NY")

    def test_recognizes_only_explicit_vehicle_miss(self):
        self.assertEqual(self.search(), "no_vehicle_match")
        for page in [
            FORM,
            "Maintenance",
            "<table>Ticket</table>",
            NO_MATCH + "<table></table>",
            NO_MATCH.replace("TEST", "DIFFERENT"),
            NO_MATCH.replace("selected", ""),
            NO_MATCH.replace("validation-summary-errors", "info"),
            NO_MATCH.replace("</li>", " A record may match.</li>"),
            NO_MATCH.replace("</ul>", "<li>Other error</li></ul>"),
            NO_MATCH + '<div class="alert">Offline</div>',
        ]:
            self.assertEqual(self.search(result=page), "review_required")

    def test_no_submission_from_unrecognized_form(self):
        for page in [
            "Maintenance",
            FORM.replace(fc.SEARCH, "https://example.invalid/"),
            FORM.replace("NEW YORK", "UNKNOWN"),
            FORM.replace("fresh", ""),
            FORM.replace("</select>", '<option value="34">NEW YORK</option></select>'),
        ]:
            with self.assertRaises(PortalError):
                self.search(form=page)

    def test_unavailable_does_not_mean_empty(self):
        for error in [
            httpx.Response(302, headers={"location": "/cmn/displayAnnouncement.aspx"}),
            httpx.Response(429),
            httpx.Response(503),
            httpx.ReadTimeout("fixture"),
        ]:
            with self.assertRaises(PortalError):
                self.search(result=error)


@override_settings(CACHES=CACHE)
class FortCollinsApiTests(APITestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        publish(CODE, prepare(CODE, fixture()))
        self.owner = User.objects.create_user(**PROFILE)
        self.vehicle = Vehicle.objects.create(
            user=self.owner, city_id=CODE, plate="TEST", state="NY"
        )
        self.url = f"{API}vehicles/{self.vehicle.pk}/fort-collins/"
        self.body = {"confirmed": True, "plate": "TEST", "state": "NY"}
        self.search = self.enterContext(patch.object(fc, "lookup", return_value="no_vehicle_match"))
        self.review = self.enterContext(patch("core.private.colorado_review"))

    def post(self, **changes):
        return self.client.post(self.url, self.body | changes, format="json")

    def test_consent_must_match_current_owned_registration(self):
        self.assertEqual(self.post().status_code, 401)
        self.client.force_authenticate(
            User.objects.create_user(**dict(PROFILE, email="other@example.invalid"))
        )
        self.assertEqual(self.post().status_code, 404)
        self.client.force_authenticate(self.owner)
        self.assertEqual(self.client.get(self.url).status_code, 405)
        for value in [False, "true", 1]:
            self.assertEqual(self.post(confirmed=value).status_code, 400)
        self.assertEqual(self.post(plate="OTHER").status_code, 404)
        self.assertEqual(self.post(state="CO").status_code, 404)
        self.search.assert_not_called()

    def test_one_time_only(self):
        self.client.force_authenticate(self.owner)
        saved = Ticket.objects.create(
            vehicle=self.vehicle, number="1234", details={"balance_cents": 50}
        )
        response = self.post()
        self.assertEqual(response.json(), {"result": "no_vehicle_match"})
        self.assertIn("no-store", response["Cache-Control"])
        self.search.assert_called_once_with("TEST", "NY")
        self.review.assert_not_called()
        self.search.return_value = "review_required"
        self.assertEqual(self.post().json(), {"result": "review_required"})
        self.review.assert_called_once_with(self.vehicle, FORT_COLLINS_REVIEW)
        self.search.side_effect = PortalError("private provider message TEST")
        error = self.post()
        self.assertEqual(error.status_code, 503)
        self.assertNotIn("TEST", str(error.json()))
        self.vehicle.refresh_from_db()
        self.assertIsNone(self.vehicle.last_success)
        self.assertEqual(Ticket.objects.get().details, saved.details)
        self.assertEqual(Vehicle.objects.count(), 1)

    def test_throttle(self):
        self.client.force_authenticate(self.owner)
        for _ in range(10):
            self.assertEqual(self.post().status_code, 200)
        self.assertEqual(self.post().status_code, 429)
        self.assertEqual(self.search.call_count, 10)
