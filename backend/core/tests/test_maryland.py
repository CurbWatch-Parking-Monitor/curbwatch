"""Synthetic registrations only. The empty RMC envelope is from both captures."""

import json
import uuid
from datetime import timedelta
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

import httpx
from django.core.cache import cache
from django.core.management import call_command
from django.test import SimpleTestCase, override_settings
from rest_framework.test import APITestCase

from core.admin_maps import BlockForm
from core.developer import queries
from core.models import City, Ticket, User, Vehicle
from core.providers import CHECKERS, baltimore, passport
from core.providers.syracuse_portal import PortalError
from core.providers.ticket_agencies import BALTIMORE, PASSPORT
from core.providers.ticket_diagnostics import review_key
from core.tasks import refresh

from .test_api import API, CACHE, PROFILE

PG = "us-md-prince-georges-county"
FREDERICK = "us-md-frederick"
EMPTY = {"status": 404, "reason": "Violation not found", "errorcode": 10, "data": []}


def install_agencies():
    # Keep unit tests small. The Compose test exercises all seven complete Census files.
    streets = [
        {
            "name": "Example St",
            "blocks": [
                {"block": 100, "from": "100", "to": "199", "lines": [[-76.9, 38.9, -76.91, 38.91]]}
            ],
        }
    ]
    with patch(
        "core.management.commands.install_ticket_agencies.street_geometry", return_value=streets
    ):
        call_command("install_ticket_agencies", verbosity=0)


def sample(n, **fields):
    return (
        dict(
            operatorid="1420",
            stateid="100",
            lpn="TEST123",
            violationnumber=f"P{n}",
            issued_on="2026-04-08",
            description="Meter",
            balance_cents=1500,
        )
        | fields
    )


def positive(rows):
    return {"status": 200, "count": len(rows), "data": rows}


@override_settings(CACHES=CACHE)
class PassportTests(SimpleTestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)

    def test_same_search_routes_by_issuer_and_state_without_browser_secrets(self):
        for code, host, operator, state, state_id in (
            (PG, "princegeorgescountymd.rmcpay.com", "1420", "MD", "100"),
            (FREDERICK, "frederickmd.rmcpay.com", "1363", "VA", "999"),
        ):
            with patch.object(passport, "HTTPSConnection") as connect:
                conn = connect.return_value
                response = conn.getresponse.return_value
                response.status = 200
                response.read.side_effect = [
                    json.dumps({"data": {"operator_id": operator}}).encode(),
                    json.dumps(
                        {
                            "data": [
                                {"state_code": "MD", "state_id": 100},
                                {"state_code": "VA", "state_id": 999},
                            ]
                        }
                    ).encode(),
                    json.dumps(EMPTY).encode(),
                ]
                self.assertEqual(CHECKERS[code]("TEST123", state=state), [])
                self.assertEqual({c.args[0] for c in connect.call_args_list}, {host})
                self.assertEqual(conn.request.call_count, 3)
                for call in conn.request.call_args_list[:2]:
                    self.assertNotIn("TEST123", str(call))
                method, target = conn.request.call_args.args
                url = urlsplit(target)
                self.assertEqual(method, "GET")
                self.assertEqual(url.path, "/rmcapi/api/violation_index.php/searchviolation")
                self.assertEqual(
                    parse_qs(url.query, keep_blank_values=True),
                    {
                        "operatorid": [operator],
                        "violationnumber": [""],
                        "stateid": [state_id],
                        "lpn": ["TEST123"],
                        "vin": [""],
                        "plate_type_id": [""],
                        "devicenumber": [""],
                        "payment_plan_id": [""],
                        "immobilization_id": [""],
                        "single_violation": ["0"],
                        "omsessiondata": [""],
                    },
                )
                self.assertEqual(
                    set(conn.request.call_args.kwargs["headers"]), {"User-Agent", "Accept"}
                )

    def test_unknown_agency_rejected_before_lookup(self):
        with patch.object(passport, "HTTPSConnection") as connect:
            with self.assertRaises(PortalError):
                passport.check("TEST123", "MD", city="unknown")
            connect.assert_not_called()

    def test_refuse_mismatched_agency_state_or_redirect_before_search(self):
        for payloads in (
            [{"data": {"operator_id": "1363"}}],
            [{"data": {"operator_id": "1420"}}, {"data": []}],
        ):
            with patch.object(passport, "get_json", side_effect=payloads) as get:
                with self.assertRaises(PortalError):
                    passport.check("TEST123", "MD", city=PG)
                self.assertNotIn("TEST123", str(get.call_args_list))
        with patch.object(passport, "HTTPSConnection") as connect:
            conn = connect.return_value
            conn.getresponse.return_value.status = 302
            with self.assertRaises(PortalError):
                passport.check("TEST123", "MD", city=PG)
            self.assertEqual(conn.request.call_count, 1)

    def test_every_tenant_resolves_its_own_operator_and_state(self):
        for i, (code, agency) in enumerate(PASSPORT.items(), 1):
            operator = agency.operator or str(5000 + i)
            with self.subTest(code=code):
                with patch.object(
                    passport,
                    "get_json",
                    side_effect=[
                        {"data": {"operator_id": operator}},
                        {"data": [{"stateid": i, "statecode": "MD"}]},
                        EMPTY,
                        EMPTY,
                    ],
                ) as get:
                    for _ in range(2):
                        self.assertEqual(CHECKERS[code]("TEST123", state="MD"), [])
                    self.assertEqual(get.call_count, 4)
                    self.assertEqual(get.call_args.args[0], agency)
                    self.assertEqual(get.call_args.args[2]["operatorid"], operator)
                    self.assertEqual(get.call_args.args[2]["stateid"], str(i))
                    self.assertIn(code, CHECKERS)

    def test_unknown_or_partial_response_is_never_empty(self):
        for result in (
            {},
            {"status": 200, "data": []},
            EMPTY | {"errorcode": 11},
            EMPTY | {"data": [sample(1)]},
            positive([sample(1)]) | {"count": 2},
            positive([sample(1)]) | {"has_more": True},
            positive([sample(1), sample(1)]),
            positive([sample(1, operatorid="1363")]),
            positive([sample(1, stateid="999")]),
            positive([sample(1, lpn="OTHER")]),
            positive([sample(1, balance_cents=1.2)]),
        ):
            with self.subTest(result=result), self.assertRaises(PortalError):
                passport.tickets(result, PASSPORT[PG], "1420", "100", "TEST123")


@override_settings(CACHES=CACHE)
class MarylandMonitoring(APITestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        install_agencies()
        self.client.force_authenticate(User.objects.create_user(**PROFILE))
        self.enterContext(patch("core.tasks.time.sleep"))
        self.send = self.enterContext(patch("core.tasks.queue_event"))

    def enroll(self, city):
        result = self.client.post(
            API + "vehicles/",
            dict(plate="TEST123", state="MD", confirmed=True, city=city),
            format="json",
        )
        self.assertEqual(result.status_code, 201, result.content)
        return Vehicle.objects.get(city_id=city)

    def run_check(self, vehicle):
        vehicle.lease = uuid.uuid4()
        vehicle.save(update_fields=["lease"])
        refresh("checks", str(vehicle.pk), str(vehicle.lease))
        vehicle.refresh_from_db()

    def test_ticket_only_catalog_and_explicit_consent(self):
        call_command("install_ticket_agencies", verbosity=0)
        self.assertEqual(City.objects.count(), len(PASSPORT) + 1)
        cities = self.client.get(API + "cities/").json()["results"]
        self.assertEqual(
            {c["code"] for c in cities if c["ticket_checks"]}, set(PASSPORT) | {BALTIMORE}
        )
        self.assertTrue(all(c["summary"]["ticket_only"] for c in cities))
        self.assertEqual(
            {c["code"]: c["summary"]["provider"] for c in cities},
            dict.fromkeys(PASSPORT, "Passport") | {BALTIMORE: "Baltimore City Open Data"},
        )
        self.assertEqual({row["city"] for row in queries.cities()["results"]}, set(PASSPORT))
        self.assertTrue(
            all(
                not row["most"] and not row["fewest"]
                for row in self.client.get(API + "streets/leaderboards/").json()
            )
        )
        self.assertEqual(
            set(BlockForm().fields["city"].queryset.values_list("pk", flat=True)), set(PASSPORT)
        )
        self.assertTrue(all(c["name"].endswith(", MD") for c in cities))
        self.assertEqual(self.client.get(API + f"cities/{PG}/snapshot/").status_code, 200)
        for params in (dict(confirmed=False), dict(state="ZZ"), dict(plate="UNKNOWN")):
            data = dict(city=PG, plate="TEST123", state="MD", confirmed=True) | params
            self.assertEqual(
                self.client.post(API + "vehicles/", data, format="json").status_code, 400
            )
        self.assertFalse(Vehicle.objects.exists())

    def test_hourly_checks_bulk_baseline_change_alerts_and_failure_recovery(self):
        vehicle = self.enroll(PG)
        rows = [sample(i) for i in range(1001)]
        update = [sample(0, balance_cents=2000), sample(1001)]
        with (
            patch.object(passport, "routing", return_value=("1420", "100")),
            patch.object(
                passport,
                "get_json",
                side_effect=[
                    positive(rows),
                    positive(update),
                    positive(update),
                    positive(update) | {"count": 3},
                    EMPTY,
                    EMPTY,
                ],
            ) as fetch,
        ):
            self.run_check(vehicle)
            self.assertEqual(vehicle.failures, 0)
            self.assertEqual(vehicle.next_check - vehicle.last_success, timedelta(hours=1))
            self.assertEqual(Ticket.objects.count(), 1001)
            self.send.assert_not_called()
            self.assertEqual(cache.get(review_key("PGCOUNTY_TICKET_PARSE_SUCCESS"))[0], vehicle.pk)
            self.run_check(vehicle)
            self.assertEqual(
                [call.args[1] for call in self.send.call_args_list], ["ticket_status", "new_ticket"]
            )
            self.run_check(vehicle)
            self.assertEqual(self.send.call_count, 2)
            last = vehicle.last_success
            self.run_check(vehicle)
            self.assertEqual(vehicle.failures, 1)
            self.assertEqual(vehicle.last_success, last)
            self.assertEqual(cache.get(review_key("PGCOUNTY_TICKET_PARSE_FAILED"))[0], vehicle.pk)
            self.run_check(vehicle)
            self.assertEqual(vehicle.failures, 0)
            self.assertEqual(Ticket.objects.count(), 1002)
            self.assertEqual(self.send.call_count, 2)
            other = self.enroll(FREDERICK)
            self.run_check(other)
            self.assertFalse(Ticket.objects.filter(vehicle=other).exists())
            self.assertEqual(fetch.call_args.args[0], PASSPORT[FREDERICK])

    def test_baltimore_pagination_filter_and_alerts(self):
        vehicle = self.enroll(BALTIMORE)
        rows = []

        def respond(request):
            self.assertEqual(request.method, "POST")
            self.assertNotIn("TEST123", str(request.url))
            args = parse_qs(request.content.decode())
            where = args["where"][0]
            self.assertIn("State='MD' AND Tag='TEST123'", where)
            self.assertIn("isDeleted IS NULL", where)
            self.assertIn("'018'", where)
            self.assertNotIn("'036'", where)
            if "returnCountOnly" in args:
                return httpx.Response(200, json={"count": len(rows)})
            start = int(args["resultOffset"][0])
            stop = start + int(args["resultRecordCount"][0])
            return httpx.Response(
                200,
                json={
                    "features": [{"attributes": row} for row in rows[start:stop]],
                    "exceededTransferLimit": stop < len(rows),
                },
            )

        def run():
            client = httpx.Client(transport=httpx.MockTransport(respond))
            with patch.object(baltimore.httpx, "Client", return_value=client):
                self.run_check(vehicle)

        run()
        self.assertEqual(vehicle.next_check - vehicle.last_success, timedelta(hours=1))
        for i in range(3):
            rows.append(
                dict(
                    ESRI_OID=i,
                    Citation=str(500 + i),
                    State="MD",
                    Tag="TEST123",
                    ViolCode="018",
                    Description="Meter",
                    ViolDate=1773000000000,
                    Balance=32.5,
                    ViolFine=25,
                )
            )
        with patch.object(baltimore, "PAGE_SIZE", 2):
            run()
        self.assertEqual(self.send.call_count, 3)
        self.assertEqual(Ticket.objects.count(), 3)
        self.assertEqual(Ticket.objects.first().details["balance_cents"], 3250)
        last = vehicle.last_success
        for invalid in (
            {"Tag": "OTHER"},
            {"State": "VA"},
            {"ViolCode": "036"},
            {"Citation": "501"},
        ):
            rows[2] = rows[0] | dict(ESRI_OID=2, Citation="502") | invalid
            run()
            self.assertEqual(vehicle.last_success, last)
        self.assertEqual(self.send.call_count, 3)
