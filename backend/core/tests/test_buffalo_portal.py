"""Offline Buffalo guest flow. No live registrations, session headers or service requests."""

import json
import time
from unittest import TestCase
from unittest.mock import Mock, patch

import httpx

from core.providers import buffalo_portal as buffalo
from core.providers import enabled_checkers
from core.providers.syracuse_portal import PortalError

# The real response had zero citations. Row fields below are provisional.
TICKET = dict(
    citationNumber="AA000001",
    issueDate="11/24/2026",
    violationDescription="Example",
    status="Open",
    balanceDue="$50.25",
)


def result(rows, plate="00DEMO", state="NY"):
    return {
        "queryId": buffalo.QUERY_ID,
        "response": {"data": {"IntegrationQuery": {"BuffaloNyParkingQuery": {"citations": rows}}}},
        "variables": {"licensePlate": plate, "licenseState": state},
    }


def read(payload):
    return buffalo.read_results(json.dumps(payload).encode(), "00DEMO", "NY")


class TicketParsing(TestCase):
    def test_other_cities_settings_do_not_disable_buffalo(self):
        with patch("core.providers.settings", Mock()) as config:
            config.PASSPORT_ENABLED_CITIES = set()
            config.ENABLE_DC_CHECKS = False
            config.ENABLE_NYC_CHECKS = False
            self.assertIs(enabled_checkers()[buffalo.CODE], buffalo.check)

    def test_empty_response_with_matching_lowercase_echo(self):
        with patch("core.providers.ticket_diagnostics._report") as report:
            self.assertEqual(read(result([], plate="00demo")), [])
            report.assert_not_called()

    def test_wrong_identity_wrong_query_or_graphql_error_is_not_empty(self):
        for payload in [
            None,
            {},
            dict(result([]), queryId="other"),
            result([], state="PA"),
            result([], plate="OTHER"),
            dict(result([]), variables={}),
            dict(result([]), errors=[{"message": "Unverified"}]),
            dict(result([]), response={"data": None}),
            result(None),
            result({}),
            result(""),
        ]:
            with self.subTest(payload=payload), self.assertRaises(PortalError):
                read(payload)
        for field, value in [("errors", [{}]), ("hasNext", True)]:
            payload = result([])
            payload["response"][field] = value
            with self.assertRaises(PortalError):
                read(payload)
        with self.assertRaises(PortalError):
            buffalo.read_results(b"<html>Login</html>", "00DEMO", "NY")

    def test_unknown_positive_is_counted_before_parsing(self):
        with patch("core.providers.ticket_diagnostics._report") as report:
            with self.assertRaises(buffalo.PositiveResultError):
                read(result([{"unknownField": "Unverified"}]))
            city, signal, counts = report.call_args.args
            self.assertEqual(
                (city, signal, counts.matched, counts.returned, counts.parsed),
                ("BUFFALO", "TICKET_PARSE_FAILED", True, 1, 0),
            )
            self.assertNotIn("00DEMO", str(report.call_args))
            self.assertNotIn("Unverified", str(report.call_args))

    def test_disagreements_do_not_identify_a_candidate(self):
        with patch("core.providers.ticket_diagnostics._report") as report:
            for payload in (
                result([TICKET], state="PA"),
                result([dict(TICKET, licensePlate="OTHER")]),
            ):
                with self.assertRaises(PortalError):
                    read(payload)
                self.assertFalse(report.call_args.args[2].matched)

    def test_invalid_or_duplicate_citations_are_not_partial_success(self):
        for fields in [
            {"citationNumber": ""},
            {"issueDate": "02/30/2026"},
            {"violationDescription": ""},
            {"status": None},
            {"balanceDue": 500},
            {"balanceDue": "$1,2.00"},
            {},
        ]:
            with self.subTest(fields=fields), self.assertRaises(PortalError):
                read(result([TICKET, TICKET | fields]))

    def test_synthetic_rows_preserve_exact_amounts_and_reported_status(self):
        rows = read(
            result(
                [
                    dict(TICKET, balanceDue="$0.00"),
                    dict(TICKET, citationNumber="00002", balanceDue="$1,000.00"),
                ]
            )
        )
        self.assertEqual([r["ticket_number"] for r in rows], ["AA000001", "00002"])
        self.assertEqual([r["balance_cents"] for r in rows], [0, 100000])
        self.assertEqual(rows[0]["status"], "Open")
        self.assertEqual(rows[0]["issued_on"], "2026-11-24")
        self.assertNotIn("00DEMO", str(rows))


def guest(**fields):
    return httpx.Response(
        200, json={"token": "guest-one", "expireDate": int(time.time() * 1000) + 60000} | fields
    )


class BuffaloSearch(TestCase):
    def setUp(self):
        self.enterContext(patch.object(buffalo, "settings", Mock(ENABLE_CHECKS=True)))
        self.respond = Mock()
        client = httpx.Client

        def offline(**kwargs):
            return client(transport=httpx.MockTransport(self.respond), **kwargs)

        self.enterContext(patch.object(buffalo.httpx, "Client", side_effect=offline))

    def test_each_check_gets_its_own_guest_and_submits_only_one_plate_query(self):
        self.respond.side_effect = [
            guest(),
            httpx.Response(200, json=result([TICKET])),
            guest(token="guest-two"),
            httpx.Response(200, json=result([], plate="other", state="PA")),
        ]
        rows = buffalo.check("00DEMO", "NY")
        self.assertEqual(rows[0]["balance_cents"], 5025)
        self.assertEqual(buffalo.check("OTHER", "PA"), [])
        requests = [call.args[0] for call in self.respond.call_args_list]
        self.assertEqual(len(requests), 4)
        for request in requests:
            self.assertEqual(request.method, "POST")
            self.assertEqual(request.headers["PayIt-AppName"], "payitgov_buffalony")
            self.assertEqual(request.headers["PayIt-Platform"], "web")
            self.assertEqual(request.headers["Content-Type"], "application/json")
            self.assertNotIn("PayIt-DeviceFingerprint", request.headers)
            self.assertNotIn("Cookie", request.headers)
        for request in requests[::2]:
            self.assertEqual(str(request.url), "https://8443-app.mobilgov.com/accounts/guest")
            self.assertNotIn("Authorization", request.headers)
            self.assertEqual(
                json.loads(request.content),
                {"appName": "payitgov_buffalony", "signUpOrigin": "web"},
            )
        for query, token, plate, state in [
            (requests[1], "guest-one", "00DEMO", "NY"),
            (requests[3], "guest-two", "OTHER", "PA"),
        ]:
            self.assertEqual(
                str(query.url),
                "https://service-api.payitgov.com/v1/api/graphql-gateway-proxy/query/"
                "6b11cb4e61e1e2e75a717733",
            )
            self.assertEqual(query.headers["Authorization"], token)
            self.assertEqual(
                json.loads(query.content),
                {"variables": {"licensePlate": plate, "licenseState": state}},
            )

    def test_invalid_registration_or_paused_checks_never_start_a_session(self):
        for plate, state in [("BAD PLATE", "NY"), ("00DEMO", "XX"), ("UNKNOWN", "NY")]:
            with self.subTest(plate=plate, state=state), self.assertRaises(PortalError):
                buffalo.check(plate, state)
        buffalo.settings.ENABLE_CHECKS = False
        with self.assertRaises(PortalError):
            buffalo.check("00DEMO", "NY")
        self.respond.assert_not_called()

    def test_invalid_or_expired_guest_never_submits_a_registration(self):
        for response in [
            httpx.Response(200, text="<html>Login</html>"),
            httpx.Response(200, json=[]),
            httpx.Response(200, json={"token": "guest-one"}),
            guest(token=None),
            guest(token=""),
            guest(token="guest\r\nAnother: value"),
            guest(token="güest"),
            guest(expireDate=None),
            guest(expireDate="invalid"),
            guest(expireDate=int(time.time() * 1000) - 1000),
        ]:
            with self.subTest(response=response):
                self.respond.reset_mock()
                self.respond.side_effect = [response]
                with self.assertRaises(PortalError):
                    buffalo.check("00DEMO", "NY")
                self.assertEqual(self.respond.call_count, 1)

    def test_http_failures_and_redirects_at_either_step_stop_the_lookup(self):
        for status in [206, 302, 307, 401, 403, 429, 500]:
            for step in (1, 2):
                with self.subTest(status=status, step=step):
                    self.respond.reset_mock()
                    failure = httpx.Response(
                        status, headers={"Location": "https://example.invalid/"}, json=result([])
                    )
                    self.respond.side_effect = [failure] if step == 1 else [guest(), failure]
                    with self.assertRaises(PortalError):
                        buffalo.check("00DEMO", "NY")
                    self.assertEqual(self.respond.call_count, step)

    def test_timeout_does_not_expose_request_or_return_empty(self):
        self.respond.side_effect = [guest(), httpx.ReadTimeout("guest-one 00DEMO")]
        with self.assertRaises(PortalError) as error:
            buffalo.check("00DEMO", "NY")
        self.assertNotIn("guest-one", str(error.exception))
        self.assertNotIn("00DEMO", str(error.exception))

    def test_wrong_registration_in_query_response_fails_the_check(self):
        self.respond.side_effect = [guest(), httpx.Response(200, json=result([], state="PA"))]
        with self.assertRaises(PortalError):
            buffalo.check("00DEMO", "NY")
