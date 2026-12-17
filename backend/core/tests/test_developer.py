"""Synthetic data only. Do not dispatch jobs or send external webhooks."""

import base64
import hashlib
import hmac
import json
import secrets
import uuid
from datetime import timedelta
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlsplit

import httpx
from asgiref.sync import async_to_sync, sync_to_async
from django.conf import settings
from django.core.cache import cache
from django.test import override_settings
from django.utils import timezone
from drf_spectacular.validation import validate_schema
from rest_framework.test import APIClient, APITestCase

from core.auth import digest
from core.developer import checks, hooks
from core.developer.access import SCOPES, Problem, throttle
from core.developer.models import (
    AgentGrant,
    DeveloperKey,
    DeveloperPlan,
    HookDelivery,
    RequestedCheck,
    Usage,
    Webhook,
)
from core.developer.operations import OPS, execute
from core.developer.rest import BASE, schema
from core.models import Ticket, User, Vehicle
from core.snapshots import prepare, publish
from core.tasks import reconcile, refresh

from .test_api import API, CACHE, CODE, PROFILE, fixture

PROFILE_URL = API + "web/profile/api-key/"
POINT = {"latitude": 43.005, "longitude": -76.1, "start": "2026-01-05T00:00:00-05:00", "hours": 1}


@override_settings(CACHES=CACHE)
class Developer(APITestCase):
    @classmethod
    def setUpTestData(cls):
        publish(CODE, prepare(CODE, fixture()))
        cls.user = User.objects.create_user(**PROFILE)
        other = User.objects.create_user(**dict(PROFILE, email="another@example.invalid"))
        cls.vehicle = Vehicle.objects.create(
            user=cls.user, city_id=CODE, state="NY", plate="DEMO123", last_success=timezone.now()
        )
        cls.unselected = Vehicle.objects.create(
            user=cls.user, city_id=CODE, state="NY", plate="SKIP123"
        )
        cls.other = Vehicle.objects.create(user=other, city_id=CODE, state="NY", plate="OTHER")
        cls.ticket = Ticket.objects.create(
            vehicle=cls.vehicle,
            number="FIRST",
            details={
                "status": "Due",
                "balance_cents": 3500,
                "issued_at": "2026-01-06T02:00:00Z",
                "internal": "hidden",
            },
        )
        cls.foreign = Ticket.objects.create(vehicle=cls.other, number="SECOND", details={})

    def write(self, action, **kwargs):
        return self.web.post(
            PROFILE_URL,
            dict(action=action, **kwargs),
            format="json",
            secure=True,
            HTTP_X_CSRFTOKEN=self.web.cookies["csrftoken"].value,
            HTTP_ORIGIN="https://testserver",
        )

    def setUp(self):
        cache.clear()
        self.web = APIClient(enforce_csrf_checks=True)
        self.web.get(API + "web/bootstrap/", secure=True)
        self.web.post(
            API + "web/auth/login/",
            PROFILE,
            format="json",
            secure=True,
            HTTP_X_CSRFTOKEN=self.web.cookies["csrftoken"].value,
            HTTP_ORIGIN="https://testserver",
        )
        self.grants = dict(
            password=PROFILE["password"], scopes=list(SCOPES), vehicles=[str(self.vehicle.pk)]
        )
        result = self.write("create", **self.grants)
        self.assertEqual(result.status_code, 200, result.content)
        self.key = DeveloperKey.objects.get()
        self.raw = result.json()["secret"]
        self.client.credentials(HTTP_X_API_KEY=self.raw)
        self.path = f"vehicles/{self.vehicle.pk}/"

    def get(self, path, code=200):
        self.wait_slot()
        r = self.client.get(BASE + path)
        self.assertEqual(r.status_code, code, r.content)
        return r.json()

    def wait_slot(self):
        cache.delete(f"developer-rate:{self.user.pk}")

    def request_check(self, nonce="test"):
        self.wait_slot()
        return self.client.post(
            BASE + self.path + "checks/", {}, format="json", HTTP_IDEMPOTENCY_KEY=nonce
        )

    def test_credentials(self):
        self.assertEqual(self.key.digest, digest(self.raw.encode()))
        self.assertNotIn(self.raw, self.web.get(PROFILE_URL).content.decode())
        self.assertEqual(self.client.get(PROFILE_URL).status_code, 401)
        self.assertEqual(self.web.post(PROFILE_URL, {}, format="json").status_code, 403)
        self.assertEqual(self.web.get(BASE + "usage/").status_code, 401)
        native = APIClient()
        token = native.post(API + "auth/login/", PROFILE, format="json").json()["token"]
        native.credentials(HTTP_AUTHORIZATION="Bearer " + token)
        self.assertEqual(native.get(PROFILE_URL).status_code, 401)
        self.assertEqual(native.get(BASE + "vehicles/").status_code, 401)
        self.assertEqual(self.client.get(API + "vehicles/").status_code, 401)
        self.assertEqual(self.write("create", **self.grants).status_code, 400)
        args = dict(self.grants, key=str(self.key.pk))
        self.assertEqual(
            self.write("replace", **dict(args, vehicles=[str(self.other.pk)])).status_code, 400
        )
        self.get("vehicles/")
        result = self.write("replace", **dict(args, scopes=["activity:read"]))
        self.assertEqual(result.status_code, 200, result.content)
        self.get("vehicles/", 401)
        self.client.credentials(HTTP_X_API_KEY=result.json()["secret"])
        self.get("vehicles/", 403)
        self.assertEqual(self.get("usage/")["reads"]["used"], 1)
        self.write("revoke", key=result.json()["key"]["id"])
        self.get("usage/", 401)

    def test_password_change(self):
        from core.recovery import replace_password

        replace_password(self.user, "Fresh_2349-new-password")
        self.get("usage/", 401)
        self.assertIsNotNone(DeveloperKey.objects.get().revoked)

    def test_privacy_and_search(self):
        vehicles = self.get("vehicles/")
        self.assertEqual(len(vehicles["results"]), 1)
        self.assertNotIn(self.vehicle.plate, str(vehicles))
        self.get(f"vehicles/{self.unselected.pk}/summary/", 404)
        self.get(f"tickets/{self.foreign.public_id}/", 404)
        self.get(f"tickets/?vehicle={self.other.pk}", 404)
        self.assertEqual(self.get(self.path + "summary/")["known_balance_cents"], 3500)
        byid = self.get(f"tickets/{self.ticket.public_id}/")
        self.assertNotIn("internal", byid)
        self.assertEqual(self.get(self.path + "tickets/")["results"], [byid])
        self.assertEqual(
            self.get("tickets/?status=outstanding&issued_to=2026-01-05")["results"], [byid]
        )
        self.assertEqual(self.get("tickets/?status=paid")["results"], [])
        self.assertEqual(len(self.get("tickets/?issued_from=2026-01-06")["coverage"]), 1)

    def test_pending_balance_is_reported_separately_from_outstanding_tickets(self):
        pending = Ticket.objects.create(
            vehicle=self.vehicle,
            number="CONTESTED",
            details=dict(status_id=13, status="Adjudication pending", balance_cents=4000),
        )
        summary = self.get(self.path + "summary/")
        self.assertEqual(summary["tickets"], 2)
        self.assertEqual(summary["outstanding"], 1)
        self.assertEqual(summary["paid"], 0)
        self.assertEqual(summary["known_balance_cents"], 7500)
        outstanding = self.get("tickets/?status=outstanding")["results"]
        self.assertEqual([t["number"] for t in outstanding], [self.ticket.number])
        contested = self.get("tickets/?status=Adjudication%20pending")["results"]
        self.assertEqual([t["number"] for t in contested], [pending.number])
        self.assertEqual(contested[0]["balance_cents"], 4000)

    def test_limits(self):
        self.assertEqual(self.get("usage/")["reads"]["limit"], 100)
        burst = self.client.get(BASE + "cities/")
        self.assertEqual(burst.status_code, 429)
        self.assertEqual(burst["Retry-After"], "1")
        self.get("cities/")
        self.get("status/")
        usage = Usage.objects.get()
        usage.reads = 99
        usage.save()
        self.get("vehicles/")
        self.assertEqual(self.get("tickets/", 429)["bucket"], "reads")
        self.assertEqual(self.get("usage/")["reads"]["remaining"], 0)
        self.assertEqual(self.request_check().status_code, 202)
        DeveloperPlan.objects.create(user=self.user, monthly_reads=101, requests_per_second=2)
        self.get("tickets/")
        self.assertEqual(self.get("usage/")["checks"]["pending"], 1)

    def test_rate_boundaries_and_plan_override(self):
        free = DeveloperPlan(user=self.user)
        other = DeveloperPlan(user_id=self.other.user_id, requests_per_second=4)
        with patch("django.core.cache.backends.locmem.time.time") as clock:
            clock.return_value = 1000.75
            throttle(free.user_id, free)
            throttle(other.user_id, other)
            clock.return_value = 1001
            throttle(other.user_id, other)
            clock.return_value = 1001.749
            with self.assertRaises(Problem):
                throttle(free.user_id, free)
            clock.return_value = 1001.75
            throttle(free.user_id, free)

    def test_rotation_preserves_rate_slot(self):
        self.get("usage/")
        with patch("core.developer.profile.check_password", return_value=True):
            result = self.write("replace", key=str(self.key.pk), **self.grants)
        self.client.credentials(HTTP_X_API_KEY=result.json()["secret"])
        self.assertEqual(self.client.get(BASE + "usage/").status_code, 429)

    def test_admin_request_cannot_be_replaced_by_an_api_lease(self):
        Vehicle.objects.filter(pk=self.vehicle.pk).update(admin_requested_at=timezone.now())
        self.assertEqual(self.request_check().status_code, 409)
        self.assertFalse(RequestedCheck.objects.exists())
        self.assertIsNone(Vehicle.objects.get(pk=self.vehicle.pk).lease)

    def test_checks_are_available_and_retries_are_idempotent(self):
        self.assertTrue(self.get("cities/")["results"][0]["ticket_checks"])
        job = self.request_check().json()["id"]
        self.assertTrue(checks.begin(job))
        self.assertEqual(self.get(f"checks/{job}/")["state"], "running")
        checks.finish(job, "failed")
        self.assertEqual(self.request_check().json()["id"], job)

    def test_agent_rate_and_grants(self):

        raw = "access-test"
        grant = AgentGrant.objects.create(
            key=self.key,
            scopes=["vehicles:read"],
            access=digest(raw.encode()),
            params={"resource": settings.MCP_ORIGIN + "/mcp"},
            expires=timezone.now() + timedelta(minutes=5),
        )
        self.get("cities/")
        with self.assertRaises(Problem) as exc:
            execute("list_vehicles", raw, {}, agent=True)
        self.assertEqual(exc.exception.status, 429)
        self.wait_slot()
        self.assertEqual(execute("list_vehicles", raw, {}, agent=True)[0]["results"], [])
        self.wait_slot()
        with self.assertRaises(Problem) as exc:
            execute(
                "request_vehicle_check",
                raw,
                {"id": str(self.vehicle.pk), "idempotency_key": "one"},
                agent=True,
            )
        self.assertEqual(exc.exception.status, 403)
        self.assertEqual(self.get("usage/")["reads"]["used"], 1)
        self.write("disconnect", key=str(self.key.pk), id=str(grant.pk))
        with self.assertRaises(Problem) as exc:
            execute("get_usage", raw, {}, agent=True)
        self.assertEqual(exc.exception.status, 401)

    def test_activity(self):
        for path in ["activity/", "activity/compare/"]:
            self.wait_slot()
            r = self.client.post(BASE + path, POINT, format="json")
            self.assertEqual(r.status_code, 200, r.content)
            self.assertIn("Example St", str(r.json()))
            self.assertIn("no-store", r["Cache-Control"])
        for invalid in [dict(latitude=0), dict(start="2026-01-01T00:00:00"), dict(hours=25)]:
            self.wait_slot()
            r = self.client.post(BASE + "activity/", POINT | invalid, format="json")
            self.assertIn(r.status_code, [404, 400])
        self.assertEqual(self.get("usage/")["reads"]["used"], 2)

    def test_contract(self):
        spec = schema()
        validate_schema(spec)
        self.assertEqual(len(spec["paths"]), 12)
        self.assertEqual(len(spec["webhooks"]), 5)
        self.assertEqual(
            set(OPS), {op["operationId"] for path in spec["paths"].values() for op in path.values()}
        )
        self.assertEqual(self.web.get(BASE + "openapi.json").status_code, 401)
        self.assertEqual(self.client.get(BASE + "openapi.json").json(), spec)
        self.assertContains(self.web.get("/docs/"), "scalar/standalone.js")
        self.assertContains(self.web.get("/docs/integrations/"), "webhook-id")

    @patch("core.tasks.time.sleep")
    def test_idempotent_refresh(self, sleep):
        result = self.request_check()
        self.assertEqual(result.status_code, 202, result.content)
        claim = result.json()["id"]
        self.assertEqual(self.request_check().json()["id"], claim)
        self.assertEqual(self.get("usage/")["checks"]["pending"], 1)
        with patch.dict(
            "core.tasks.CHECKERS",
            {CODE: lambda *a, **k: [{"ticket_number": "NEW", "status": "Due"}]},
        ):
            refresh.run("developer", str(self.vehicle.pk), claim)
            refresh.run("developer", str(self.vehicle.pk), claim)
        data = self.get("checks/" + claim + "/")
        self.assertEqual(data["state"], "succeeded", data)
        self.assertEqual(data["new"], 1)
        self.assertEqual(self.get("usage/")["checks"]["used"], 1)
        self.assertEqual(self.request_check("next").status_code, 429)
        self.assertEqual(self.request_check().json()["id"], claim)
        self.assertEqual(RequestedCheck.objects.count(), 1)

    @patch("core.tasks.time.sleep")
    def test_scheduled_and_developer_checks_share_a_lookup_but_not_results(self, sleep):
        job = self.request_check().json()["id"]
        lease = uuid.uuid4()
        Vehicle.objects.filter(pk=self.other.pk).update(plate=self.vehicle.plate, lease=lease)
        # This is already in the other subscriber's history, but new for this API key.
        provider = Mock(
            return_value=[self.foreign.details | {"ticket_number": "SECOND", "status": "Due"}]
        )
        with patch.dict("core.tasks.CHECKERS", {CODE: provider}):
            refresh.run("checks", str(self.other.pk), str(lease))
            refresh.run("developer", str(self.vehicle.pk), job)
        provider.assert_called_once()
        result = self.get("checks/" + job + "/")
        self.assertEqual(result["state"], "succeeded")
        self.assertEqual(result["new"], 1)
        self.assertEqual(result["changed"], 0)
        self.assertEqual(self.get("usage/")["checks"]["used"], 1)
        self.assertEqual(Ticket.objects.filter(vehicle=self.other).count(), 1)
        self.assertTrue(Ticket.objects.filter(vehicle=self.vehicle, number="SECOND").exists())

    @patch("core.tasks.time.sleep")
    def test_api_request_arriving_during_a_shared_lookup(self, sleep):
        lease = uuid.uuid4()
        Vehicle.objects.filter(pk=self.other.pk).update(plate=self.vehicle.plate, lease=lease)

        def during_lookup(*args, **kwargs):
            self.request_check()
            return []

        provider = Mock(side_effect=during_lookup)
        with patch.dict("core.tasks.CHECKERS", {CODE: provider}):
            refresh.run("checks", str(self.other.pk), str(lease))
            job = RequestedCheck.objects.get()
            self.assertEqual(job.state, "succeeded")
            refresh.run("developer", str(self.vehicle.pk), str(job.pk))
        provider.assert_called_once()
        self.assertEqual(self.get("usage/")["checks"]["pending"], 0)

    @patch("core.tasks.time.sleep")
    def test_release_on_failure_and_cancel(self, sleep):
        claim = self.request_check().json()["id"]
        with patch.dict("core.tasks.CHECKERS", {CODE: lambda *a, **k: 1 / 0}):
            refresh.run("developer", str(self.vehicle.pk), claim)
        self.assertEqual(self.get("checks/" + claim + "/")["state"], "failed")
        self.assertEqual(self.get("usage/")["checks"]["remaining"], 5)
        RequestedCheck.objects.update(created=timezone.now() - timedelta(hours=1))
        self.request_check("next")
        self.vehicle.delete()
        checks.maintain(timezone.now())
        self.assertEqual(self.get("usage/")["checks"]["pending"], 0)

    @patch("core.developer.hooks.send")
    def test_webhooks(self, send):
        r = self.write(
            "subscribe",
            key=str(self.key.pk),
            destination="https://example.invalid/events",
            events=list(hooks.EVENTS),
            vehicles=self.grants["vehicles"],
        )
        self.assertEqual(r.status_code, 200, r.content)
        secret = base64.b64decode(r.json()["signing_secret"].removeprefix("whsec_"))

        def accept(url, body, headers):
            msg = (headers["webhook-id"] + "." + headers["webhook-timestamp"] + ".").encode() + body
            self.assertEqual(
                headers["webhook-signature"],
                "v1," + base64.b64encode(hmac.digest(secret, msg, "sha256")).decode(),
            )
            self.assertNotIn(self.vehicle.plate, body.decode())
            return 200, json.loads(body).get("challenge", "").encode()

        send.side_effect = accept
        hooks.flush()
        self.assertTrue(Webhook.objects.get().verified)
        reconcile(
            self.vehicle, [{"ticket_number": "FIRST", "balance_cents": 0, "status": "Paid in full"}]
        )
        hooks.flush()
        self.assertEqual(HookDelivery.objects.filter(state="sent").count(), 3)
        self.assertEqual(send.call_count, 3)

        # A retry has the same event ID. The sixth unsuccessful attempt is terminal.
        hooks.emit(self.vehicle, "ticket.created", self.ticket.public_id)
        item = HookDelivery.objects.get(state="pending")
        send.side_effect = None
        send.return_value = (503, b"")
        for attempt in range(1, 7):
            HookDelivery.objects.filter(pk=item.pk).update(due=timezone.now())
            hooks.flush()
            item.refresh_from_db()
            self.assertEqual(item.attempts, attempt)
            self.assertEqual(send.call_args.args[2]["webhook-id"], str(item.pk))
        self.assertEqual(item.state, "failed")
        hooks.emit(self.vehicle, "ticket.created", self.ticket.public_id)
        self.write("revoke", key=str(self.key.pk))
        hooks.flush()
        self.assertEqual(send.call_count, 9)
        self.assertTrue(HookDelivery.objects.filter(state="cancelled").exists())

    def test_disallow_private_destinations(self):
        self.assertRaises(ValueError, hooks.send, "https://127.0.0.1/", b"", {})
        with patch(
            "core.developer.hooks.socket.getaddrinfo",
            return_value=[
                (None, None, None, None, ("8.8.8.8", 443)),
                (None, None, None, None, ("10.0.0.1", 443)),
            ],
        ):
            self.assertRaises(ValueError, hooks.send, "https://example.invalid/", b"", {})

    def test_rollover_and_exhaustion(self):
        self.get("usage/")
        Usage.objects.update(checks=5)
        self.assertEqual(self.request_check().json()["bucket"], "checks")
        self.assertEqual(self.get("usage/")["reads"]["remaining"], 100)
        Usage.objects.update(checks=4)
        job = self.request_check().json()["id"]
        self.assertEqual(self.request_check().json()["id"], job)
        with patch("django.utils.timezone.now", return_value=timezone.now() + timedelta(days=32)):
            checks.finish(job, "succeeded")
            checks.finish(job, "failed")
            self.assertEqual(self.get("usage/")["checks"]["used"], 0)
        self.assertEqual(self.get("usage/")["checks"]["used"], 5)
        self.assertEqual(self.get("usage/")["checks"]["pending"], 0)

    def test_scheduled_overlap_and_timeout(self):
        Vehicle.objects.filter(pk=self.vehicle.pk).update(lease=uuid.uuid4())
        self.assertEqual(self.request_check().json()["code"], "check_in_progress")
        self.assertEqual(self.get("usage/")["checks"]["pending"], 0)
        Vehicle.objects.filter(pk=self.vehicle.pk).update(lease=None)
        with patch.object(checks, "DAILY_PROVIDER_BUDGET", 0):
            self.assertEqual(self.request_check().json()["code"], "checks_paused")
        job = self.request_check().json()["id"]
        checks.maintain(timezone.now() + checks.LEASE)
        checks.finish(job, "succeeded")
        self.assertEqual(self.get(f"checks/{job}/")["state"], "failed")
        self.assertEqual(self.get("usage/")["checks"]["remaining"], 5)

    def test_agent_job_idempotency_and_revocation(self):
        token = "check-agent"
        grant = AgentGrant.objects.create(
            key=self.key,
            scopes=["checks:run"],
            access=digest(token.encode()),
            params={"resource": settings.MCP_ORIGIN + "/mcp"},
            expires=timezone.now() + timedelta(minutes=5),
            refresh_expires=timezone.now() + timedelta(days=1),
        )
        grant.vehicles.add(self.vehicle)
        args = {"id": str(self.vehicle.pk), "idempotency_key": "test"}
        job = execute("request_vehicle_check", token, args, agent=True)[0]
        self.assertEqual(self.request_check().json()["id"], job["id"])
        self.assertEqual(RequestedCheck.objects.count(), 1)
        self.write("disconnect", key=str(self.key.pk), id=str(grant.pk))
        self.assertFalse(checks.begin(job["id"]))
        self.assertEqual(self.get("usage/")["checks"]["pending"], 0)
        self.assertEqual(self.get("checks/" + job["id"] + "/")["state"], "cancelled")

    def test_no_charge_for_unchanged_nyc(self):
        from core.providers import new_york_city as nyc

        publish(nyc.CODE, prepare(nyc.CODE, dict(fixture(), city="New York City, NY")))
        stamp = timezone.now()
        Vehicle.objects.filter(pk=self.vehicle.pk).update(city_id=nyc.CODE, source_updated_at=stamp)
        job = self.request_check().json()["id"]
        with patch("core.tasks.nyc_finance.release_time", return_value=stamp):
            refresh.run("developer", str(self.vehicle.pk), job)
        self.assertEqual(self.get(f"checks/{job}/")["state"], "unchanged")
        self.assertEqual(self.get("usage/")["checks"]["remaining"], 5)

    @patch("core.tasks.time.sleep")
    def test_dc_partial_result(self, sleep):
        from core.providers import washington_dc as dc

        publish(dc.CODE, prepare(dc.CODE, dict(fixture(), city="Washington, DC")))
        Vehicle.objects.filter(pk=self.vehicle.pk).update(city_id=dc.CODE)
        job = self.request_check().json()["id"]
        with patch.dict("core.tasks.CHECKERS", {dc.CODE: lambda *args, **kwargs: []}):
            refresh.run("developer", str(self.vehicle.pk), job)
        self.assertEqual(self.get(f"checks/{job}/")["state"], "succeeded")
        info = self.get(self.path + "summary/")
        self.assertFalse(info["complete"])
        self.assertEqual(info["paid"], 0)

    def test_authorize_agent(self):
        # APITestCase keeps its transaction open across the ASGI requests.
        with patch("core.developer.server.close_old_connections"):
            async_to_sync(self.oauth_flow)()

    async def oauth_flow(self):
        from core.developer.server import app, tools

        listed = await tools(None, None)
        self.assertEqual({tool.name for tool in listed.tools}, set(OPS))
        resource = settings.MCP_ORIGIN + "/mcp"
        callback = "https://agent.example.org/return"
        verifier = secrets.token_urlsafe(32)
        challenge = (
            base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
            .decode()
            .rstrip("=")
        )
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url=settings.MCP_ORIGIN
        ) as client:
            discovery = await client.get("/.well-known/oauth-protected-resource/mcp")
            self.assertEqual(discovery.json()["resource"], resource)
            registration = await client.post(
                "/register",
                json={
                    "redirect_uris": [callback],
                    "client_name": "Test agent",
                    "scope": "activity:read",
                    "token_endpoint_auth_method": "none",
                    "grant_types": ["authorization_code", "refresh_token"],
                    "response_types": ["code"],
                },
            )
            client_id = registration.json()["client_id"]
            params = dict(
                client_id=client_id,
                redirect_uri=callback,
                code_challenge=challenge,
                code_challenge_method="S256",
                response_type="code",
                state="return",
                scope="activity:read",
                resource=resource,
            )
            wrong = await client.get(
                "/authorize", params=dict(params, resource="https://other.example.org/mcp")
            )
            self.assertNotIn("#settings/developer/", wrong.headers.get("location", ""))
            consent = await client.get("/authorize", params=params)
            nonce = consent.headers["location"].split("#settings/developer/")[1]
            decision = await sync_to_async(self.write)(
                "connect", key=str(self.key.pk), nonce=nonce, scopes=["activity:read"]
            )
            args = parse_qs(urlsplit(decision.json()["redirect"]).query)
            self.assertEqual(args["state"], ["return"])
            data = dict(
                client_id=client_id,
                redirect_uri=callback,
                code=args["code"][0],
                code_verifier=verifier,
                grant_type="authorization_code",
                resource=resource,
            )
            invalid = await client.post(
                "/token", data=dict(data, code_verifier=secrets.token_urlsafe(32))
            )
            self.assertEqual(invalid.status_code, 400)
            result = await client.post("/token", data=data)
            self.assertEqual(result.status_code, 200)
            self.assertEqual((await client.post("/token", data=data)).status_code, 400)
            refresh_data = dict(
                client_id=client_id,
                grant_type="refresh_token",
                resource=resource,
                refresh_token=result.json()["refresh_token"],
            )
            pair = await client.post("/token", data=refresh_data)
            self.assertEqual(pair.status_code, 200)
            self.assertEqual((await client.post("/token", data=refresh_data)).status_code, 400)
            await sync_to_async(self.write)("revoke", key=str(self.key.pk))
            refresh_data["refresh_token"] = pair.json()["refresh_token"]
            self.assertEqual((await client.post("/token", data=refresh_data)).status_code, 400)
