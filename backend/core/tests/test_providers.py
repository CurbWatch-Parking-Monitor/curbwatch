from datetime import UTC, datetime
from unittest.mock import patch

import httpx
from django.test import SimpleTestCase

from core.providers import syracuse
from core.providers.syracuse_portal import PortalError, SyracusePortal, normalize_ticket
from core.snapshots import prepare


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
