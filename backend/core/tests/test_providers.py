from datetime import UTC, datetime
from importlib import import_module
from unittest.mock import patch

import httpx
from django.db import connection
from django.test import SimpleTestCase, TestCase

from core.models import Notification, Ticket, User, Vehicle
from core.providers import syracuse, washington_dc
from core.providers.syracuse_portal import PortalError, SyracusePortal, normalize_ticket
from core.snapshots import prepare, publish
from core.tasks import reconcile

from .test_api import CODE, PROFILE, fixture


class Providers(SimpleTestCase):
    def test_portal_filters_identity_and_payload(self):
        raw = {
            "ticket_number": "SYN1",
            "plate_number": "demo-123",
            "balance": {"$numberDecimal": "4.22"},
            "violation": {"display_text": "Synthetic", "amount": "12.34"},
            "unneeded": "sensitive",
        }
        ticket = normalize_ticket(raw, "DEMO123")
        self.assertEqual(ticket["fine_cents"], 1234)
        self.assertEqual(ticket["balance_cents"], 422)
        self.assertNotIn("sensitive", str(ticket))
        for plate in ["SYN2", None]:
            with self.assertRaises(PortalError):
                normalize_ticket(dict(raw, plate_number=plate), "DEMO123")

    def test_syracuse_adjudication_pending_keeps_reported_balance(self):
        for code, balance in [(13, "40.00"), ("13", "40.00"), (13, "0")]:
            with self.subTest(code=code, balance=balance):
                ticket = normalize_ticket(
                    dict(ticket_number="SYN1", tstatusid=code, tstatus="Open", balance=balance)
                )
                self.assertEqual(ticket["status_id"], 13)
                self.assertEqual(ticket["status"], "Adjudication pending")
                self.assertEqual(ticket["balance_cents"], 4000 if balance == "40.00" else 0)
        unknown = normalize_ticket(dict(ticket_number="SYN2", tstatusid=96, balance="40.00"))
        self.assertEqual(unknown["status"], "Status 96")

    def test_search_contract(self):
        def mock(request):
            if request.url.path == "/tickets/":
                return httpx.Response(200, headers={"set-cookie": "AW9_CSRF=synthetic; Path=/"})
            self.assertEqual(request.url.params["cmd"], "search_tickets")
            self.assertEqual(request.headers["X-CSRF-Token"], "synthetic")
            return httpx.Response(200, text='$("#no_tickets_found").modal();')

        with SyracusePortal("https://example.invalid") as portal:
            portal.client.close()
            portal.client = httpx.Client(
                base_url=portal.base_url, transport=httpx.MockTransport(mock)
            )
            self.assertEqual(portal.search("SYN1"), [])
        with self.assertRaises(PortalError):
            SyracusePortal.payload(httpx.Response(200, text="Error: no tickets found"))

    def test_all_categories_retained(self):
        streets = [
            {
                "properties": {"STREET_NAM": "Example St", "BLOCK": 100},
                "geometry": {"type": "LineString", "coordinates": [[-76, 43], [-76.1, 43]]},
            }
        ]

        def row(day, description, status="Open"):
            return {
                "location": "103 Example Street",
                "description": description,
                "status": status,
                "issued_date": int(day.timestamp() * 1000),
                "amount": 10,
            }

        date = datetime(2026, 1, 1, tzinfo=UTC)
        tickets = [
            row(date, description) for description in ["Meter", "Odd/even", "permit", "Hydrant"]
        ] + [row(date, "Meter", "Dismissed"), row(datetime(2026, 12, 31, tzinfo=UTC), "Meter")]
        snapshot = syracuse.build(
            streets,
            ({"attributes": t} for t in tickets),
            date.date(),
            datetime(2026, 12, 30, tzinfo=UTC).date(),
        )
        city, blocks = prepare("us-ny-syracuse", snapshot)
        self.assertEqual(city["summary"]["tickets"], 5)
        self.assertEqual(city["summary"]["uncategorized"], 0)
        self.assertEqual(len(blocks[0].slots), 1)

    def test_incomplete_or_changed_feed_rejected(self):
        version = {"editingInfo": {"dataLastEditDate": 123}}
        for ids in [[], [1, 1], [1, 2]]:
            replies = [
                version,
                {"count": 2},
                {"objectIds": [1, 2]},
                {"features": [{"attributes": {"ObjectId": n}} for n in ids]},
                {"editingInfo": {"dataLastEditDate": 124}},
            ]
            with (
                patch.object(syracuse, "request", side_effect=replies),
                self.assertRaises(RuntimeError),
            ):
                list(syracuse.fetch_tickets())


class SavedSyracuseTickets(TestCase):
    def test_pending_upgrade_is_city_specific_and_silent_on_recheck(self):
        user = User.objects.create_user(**PROFILE)
        row = normalize_ticket(dict(ticket_number="CASE1", tstatusid=13, balance="40.00"))
        old = dict(row, status="Status 13")
        for code, name in [(CODE, "Syracuse, NY"), (washington_dc.CODE, "Washington, DC")]:
            publish(code, prepare(code, dict(fixture(), city=name)))
            car = Vehicle.objects.create(user=user, city_id=code, state="NY", plate="TEST")
            Ticket.objects.create(vehicle=car, number="CASE1", details=old)
        ticket = Ticket.objects.get(vehicle__city_id=CODE)
        timestamp = ticket.updated_at
        migration = import_module("core.migrations.0026_syracuse_pending")
        with connection.cursor() as cursor:
            cursor.execute(migration.Migration.operations[0].sql)
        ticket.refresh_from_db()
        self.assertEqual(ticket.details, row)
        self.assertEqual(ticket.updated_at, timestamp)
        self.assertEqual(Ticket.objects.get(vehicle__city_id=washington_dc.CODE).details, old)
        self.assertEqual(reconcile(ticket.vehicle, [row])["changed"], 0)
        self.assertFalse(Notification.objects.exists())
