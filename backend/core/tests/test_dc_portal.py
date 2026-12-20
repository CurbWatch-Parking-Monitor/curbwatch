import base64
import json
import os
from unittest.mock import Mock, patch
from urllib.parse import parse_qs

import httpx
from django.test import SimpleTestCase

from core.providers import capsolver
from core.providers import dc_portal as dc
from core.providers.syracuse_portal import PortalError


def input_page(errors=(), plate="DEMO123", state="MD"):
    return f'''<form name="inputForm" action="{dc.SUBMIT}">
        <input type="hidden" name="clientcode" value="09">
        <input type="hidden" name="requestType" value="submit">
        <input type="hidden" name="requestCount" value="1">
        <input type="hidden" name="clientAccount" value="7">
        <input name="plateNumber" value="{plate}">
        <select name="statePlate"><option value="{state}" selected>State</option></select>
        <img id="captcha" src="{dc.CAPTCHA}">
        {"".join(f'<li class="error">{error}</li>' for error in errors)}
        </form>'''


def results():
    return """<form name="selectForm" action="/pbw/selectAction.doh">
        <b>Inquiring Document: Plate&nbsp;MDDEMO123</b>
        <table><tr><td><table>
        <tr><td>Ticket&nbsp;Number</td><td>Issue Date</td><td>Violation</td>
        <td>Location</td><td>Amount</td></tr>
        <tr><td class="tick-red"><span class="error">**</span>123456789</td>
        <td>10/11/2026</td><td>EXAMPLE VIOLATION</td><td>EXAMPLE ST NW</td><td>$200.00</td></tr>
        <tr><td><input name="ticketTotalPayment" value="200.00"></td></tr>
        <tr><td class="tick-black">987654321</td><td>10/12/2026</td><td>SECOND VIOLATION</td>
        <td>OTHER ST NE</td><td>$25.50</td></tr>
        <tr><td><input name="ticketTotalPayment" value="25.50"></td></tr>
        </table></td></tr></table>
        <input name="allTotalPayment" value="225.50">
        <span class="error">**</span>Adjudication requested
        </form>"""


class CapSolver(SimpleTestCase):
    def test_image_task_is_synchronous_and_contains_no_plate_data(self):
        def respond(request):
            self.assertEqual(str(request.url), "https://api.capsolver.com/createTask")
            self.assertEqual(
                json.loads(request.content),
                {
                    "clientKey": "synthetic-secret",
                    "task": {
                        "type": "ImageToTextTask",
                        "module": "common",
                        "body": base64.b64encode(b"image").decode(),
                    },
                },
            )
            self.assertNotIn("cookie", request.headers)
            return httpx.Response(
                200, json={"errorId": 0, "status": "ready", "solution": {"text": " Ab12 "}}
            )

        client = httpx.Client(transport=httpx.MockTransport(respond))
        with (
            patch.dict(os.environ, CAPSOLVER_API_KEY="synthetic-secret"),
            patch.object(capsolver.httpx, "Client", return_value=client),
        ):
            self.assertEqual(capsolver.solve_image(b"image"), "Ab12")

    def test_missing_key_does_not_make_a_request(self):
        with (
            patch.dict(os.environ, CAPSOLVER_API_KEY=""),
            patch.object(capsolver.httpx, "Client") as client,
        ):
            with self.assertRaises(capsolver.CapSolverError):
                capsolver.solve_image(b"image")
            client.assert_not_called()

    def test_failures_are_sanitized_and_never_polled_or_retried(self):
        for response in [
            httpx.Response(401, text="synthetic-secret"),
            httpx.Response(200, text="not JSON"),
            httpx.Response(200, json=[]),
            httpx.Response(200, json={"errorId": 1, "errorDescription": "synthetic-secret"}),
            httpx.Response(200, json={"errorId": 0, "status": "processing", "taskId": "synthetic"}),
            httpx.Response(200, json={"errorId": 0, "status": "ready", "solution": {"text": ""}}),
            httpx.Response(200, json={"errorId": 0, "status": "ready", "solution": []}),
        ]:
            calls = []

            def respond(request, calls=calls, response=response):
                calls.append(request)
                return response

            client = httpx.Client(transport=httpx.MockTransport(respond))
            with (
                self.subTest(response=response),
                patch.dict(os.environ, CAPSOLVER_API_KEY="synthetic-secret"),
                patch.object(capsolver.httpx, "Client", return_value=client),
            ):
                with self.assertRaises(capsolver.CapSolverError) as error:
                    capsolver.solve_image(b"image")
                self.assertNotIn("synthetic-secret", str(error.exception))
                self.assertEqual(len(calls), 1)


class DCPortal(SimpleTestCase):
    def test_real_layout_preserves_date_only_and_ambiguous_status(self):
        rows = dc.tickets(dc.Page(results()), "DEMO123", "MD")
        self.assertEqual([row["balance_cents"] for row in rows], [20000, 2550])
        self.assertEqual(rows[0]["status"], "Adjudication requested")
        self.assertEqual(rows[1]["status"], "Paid or ineligible for adjudication")
        self.assertEqual(rows[0]["issued_on"], "2026-10-11")
        self.assertIsNone(rows[0]["issued_at"])
        self.assertNotIn("fine_cents", rows[0])
        self.assertNotIn("DEMO123", str(rows))

    def test_only_explicit_matching_empty_response_is_empty(self):
        self.assertEqual(
            dc.tickets(dc.Page(input_page(["Plate is not found"])), "DEMO123", "MD"), []
        )
        for html in [
            input_page(),
            input_page([dc.CAPTCHA_ERROR]),
            input_page(["Error: Plate is not found"]),
            input_page(["Plate is not found", dc.CAPTCHA_ERROR]),
            input_page(["Plate is not found"], plate="OTHER"),
            input_page(["Plate is not found"], state="NY"),
            input_page(["Plate is not found"]).replace("</form>", ""),
        ]:
            with self.subTest(html=html), self.assertRaises(PortalError):
                dc.tickets(dc.Page(html), "DEMO123", "MD")

    def test_explicit_empty_can_reset_to_dc_but_must_match_the_search_form(self):
        for message in ("Plate is not found", "The Plate entered has a balance of $0.00."):
            html = input_page([message], state="DC").replace(
                "</select>", '<option value="MD">Maryland</option></select>'
            )
            self.assertEqual(dc.tickets(dc.Page(html), "DEMO123", "MD"), [])
            for bad in (
                input_page([message], state="DC"),  # Submitted state is missing.
                html.replace('value="09"', 'value="73"'),
                html.replace('value="DEMO123"', 'value="OTHER"'),
                html.replace('value="DC"', 'value="NY"'),
                html.replace(message, "Plate number is too long"),
                html.replace("</form>", '<input name="allTotalPayment" value="10.00"></form>'),
                html + results(),
            ):
                with self.subTest(message=message, html=bad), self.assertRaises(PortalError):
                    dc.tickets(dc.Page(bad), "DEMO123", "MD")

    def test_identity_completeness_and_amounts_are_validated(self):
        for html in [
            results().replace("MDDEMO123", "NYDEMO123"),
            results().replace("MDDEMO123", "MDOTHER"),
            results().replace("987654321", "123456789"),
            results().replace('value="225.50"', 'value="999.00"'),
            results().replace('value="25.50"', 'value="0.00"'),
            results().replace("$25.50", "$invalid"),
            results().replace("10/12/2026", "13/12/2026"),
            results().replace("</form>", ""),
            results().replace("<td>OTHER ST NE</td>", ""),
        ]:
            with self.subTest(html=html), self.assertRaises(PortalError):
                dc.tickets(dc.Page(html), "DEMO123", "MD")

    def lookup(self, replies, solve):
        calls = []

        def respond(request):
            calls.append(request)
            if request.method == "GET" and str(request.url) == dc.BASE + dc.INPUT:
                return httpx.Response(
                    200,
                    text=input_page(),
                    headers={"set-cookie": "JSESSIONID=synthetic; Path=/pbw"},
                )
            self.assertIn("JSESSIONID=synthetic", request.headers["cookie"])
            if request.method == "GET" and request.url.path == dc.CAPTCHA:
                return httpx.Response(200, content=b"image", headers={"content-type": "image/jpeg"})
            self.assertEqual(request.method, "POST")
            self.assertEqual(request.url.path, dc.SUBMIT)
            fields = parse_qs(request.content.decode(), keep_blank_values=True)
            self.assertEqual(fields["plateNumber"], ["DEMO123"])
            self.assertEqual(fields["statePlate"], ["MD"])
            self.assertEqual(fields["ticketNumber"], [""])
            self.assertEqual(fields["captchaSText"], ["AB12"])
            return httpx.Response(200, text=replies.pop(0))

        client = httpx.Client(base_url=dc.BASE, transport=httpx.MockTransport(respond))
        with (
            patch.object(dc.httpx, "Client", return_value=client),
            patch.object(dc, "solve_image", solve),
        ):
            return dc.check("DEMO123", "MD"), calls

    def test_lookup_keeps_session_and_only_posts_search(self):
        solve = Mock(return_value="AB12")
        rows, calls = self.lookup([results()], solve)
        self.assertEqual(len(rows), 2)
        self.assertEqual(len(calls), 3)
        solve.assert_called_once_with(b"image")

    def test_captcha_rejection_retries_once_with_a_new_image(self):
        solve = Mock(return_value="AB12")
        rows, calls = self.lookup([input_page([dc.CAPTCHA_ERROR]), results()], solve)
        self.assertEqual(len(rows), 2)
        self.assertEqual(len(calls), 6)
        self.assertEqual(solve.call_count, 2)
        solve = Mock(return_value="AB12")
        with self.assertRaises(PortalError):
            self.lookup([input_page([dc.CAPTCHA_ERROR])] * 2, solve)
        self.assertEqual(solve.call_count, 2)

    def test_solver_error_does_not_submit_or_retry(self):
        solve = Mock(side_effect=capsolver.CapSolverError("unavailable"))
        with self.assertRaises(capsolver.CapSolverError):
            self.lookup([], solve)
        solve.assert_called_once()
