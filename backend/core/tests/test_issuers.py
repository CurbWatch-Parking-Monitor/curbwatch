import json
from unittest.mock import Mock, patch

from django.test import TestCase

from core.archive import merge_feed
from core.models import City, Notification, PublicViolation, Ticket, User, Vehicle
from core.providers import new_york_city as nyc
from core.providers import nyc_source, syracuse
from core.providers.issuers import identifier, officer_fields
from core.providers.syracuse_portal import normalize_ticket
from core.snapshots import prepare, publish
from core.tasks import reconcile

from .test_api import CODE, PROFILE, fixture
from .test_archive import feature
from .test_nyc import END, ISSUE


class IssuerTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        publish(CODE, prepare(CODE, fixture()))
        publish(nyc.CODE, prepare(nyc.CODE, dict(fixture(), city="New York City, NY")))

    def test_only_explicit_identifiers(self):
        for value in (None, {}, [], True, 0, "0000", "N/A", "Unknown", "First Last", "1" * 65):
            self.assertIsNone(identifier(value))
        self.assertEqual(
            officer_fields(dict(ISSUING_AGENCY_CODE=123, issuer_precinct=42, officer="Name")), {}
        )

    def test_nyc_export_backfills_without_changing_map_data(self):
        city = City.objects.get(pk=nyc.CODE)
        merge_feed(city, nyc, [json.dumps(ISSUE)])
        saved = PublicViolation.objects.get()
        self.assertIsNone(saved.officer_id)
        with (
            patch.object(nyc_source, "extract", return_value=Mock()) as extract,
            patch.object(nyc_source, "verified_rows", return_value=[(*ISSUE, "007012")]),
        ):
            rows = nyc_source.read_issues("year", 2, END, END, {str(END): 1})
            merge_feed(city, nyc, map(json.dumps, rows))
            self.assertTrue(extract.call_args.args[1].endswith(",issuer_code"))
        saved.refresh_from_db()
        self.assertEqual(saved.officer_id, "007012")
        self.assertIsNone(saved.badge_number)
        self.assertEqual(saved.feature, list(ISSUE))
        for code in ("100020", "", "0"):
            merge_feed(city, nyc, [json.dumps((*ISSUE, code))])
            saved.refresh_from_db()
            self.assertEqual(saved.officer_id, "100020")

    def test_arcgis_preserves_identifiers_across_date_correction(self):
        city = City.objects.get(pk=CODE)
        row = feature(1, "2026-01-31", "Issued")
        row["attributes"].update(BADGE_NUMBER=" 00042 ", OFFICER_ID=901)
        merge_feed(city, syracuse, [json.dumps(row)])
        saved = PublicViolation.objects.get()
        self.assertNotIn("OFFICER_ID", saved.feature["attributes"])
        self.assertNotIn("BADGE_NUMBER", saved.feature["attributes"])
        merge_feed(city, syracuse, [json.dumps(feature(1, "2026-02-01", "Paid"))], full=True)
        saved.refresh_from_db()
        self.assertEqual((saved.badge_number, saved.officer_id), ("00042", "901"))
        self.assertEqual(saved.status, "Paid")

    def test_account_metadata_corrections_are_silent_and_rows_reusable(self):
        user = User.objects.create_user(**PROFILE)
        vehicle = Vehicle.objects.create(user=user, city_id=CODE, state="NY", plate="SYN1")
        raw = dict(ticket_number="S1", plate_number="SYN1", badge_number="00-A2", officerid=123)
        row = normalize_ticket(raw, "SYN1")
        reconcile(vehicle, [row])
        ticket = Ticket.objects.get()
        self.assertEqual((ticket.badge_number, ticket.officer_id), ("00-A2", "123"))
        self.assertEqual(row["badge_number"], "00-A2")
        self.assertNotIn("badge_number", ticket.details)
        self.assertNotIn("officer_id", ticket.details)
        timestamp = ticket.updated_at
        result = reconcile(vehicle, [dict(row, officer_id="S-95", badge_number=None)])
        self.assertEqual(result["changes"], [])
        ticket.refresh_from_db()
        self.assertEqual(ticket.updated_at, timestamp)
        self.assertEqual(Notification.objects.count(), 1)
        reconcile(vehicle, [dict(ticket.details, status="Paid", badge_number="009")])
        ticket.refresh_from_db()
        self.assertEqual((ticket.badge_number, ticket.officer_id), ("009", "S-95"))
        self.assertEqual(ticket.details["status"], "Paid")
