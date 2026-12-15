"""Synthetic observations exercise the same code as board and receipt calculations."""

import json
from datetime import UTC, datetime, timedelta
from unittest.mock import patch

from django.test import TestCase

from core.friends import stats
from core.friends.coverage import MonitoringSpan
from core.friends.models import FriendSelection
from core.models import City, Ticket, Vehicle
from core.providers import nyc_finance, syracuse_portal
from core.tasks import reconcile

from .test_friends import account

BASELINE = datetime(2025, 1, 1, 16, tzinfo=UTC)
THROUGH = BASELINE + timedelta(days=9)
START, END = BASELINE.date(), THROUGH.date()


class FriendsStatsTests(TestCase):
    def setUp(self):
        self.owner = account("tony")
        self.selection = FriendSelection.objects.create(user=self.owner)

    def enroll(self, code=stats.SYRACUSE, plate="EXAMPLE", *, observed=True, owner=None):
        city, _ = City.objects.get_or_create(
            code=code,
            defaults=dict(
                name="Synthetic",
                state="NY",
                timezone="America/New_York",
                coverage_start=START,
                coverage_end=END,
                weeks=2,
                generated_at=THROUGH,
                revision="1",
                snapshot=b"",
                summary={},
            ),
        )
        vehicle = Vehicle.objects.create(
            city=city,
            plate=plate,
            user=owner or self.owner,
            state="NY",
            notifications_enabled=False,
        )
        self.selection.vehicles.add(vehicle)
        if observed:
            vehicle.last_success = THROUGH
            vehicle.save(update_fields=["last_success"])
            MonitoringSpan.objects.create(vehicle=vehicle, started_at=BASELINE, through=THROUGH)
        return vehicle

    def read(self, start=START, end=END):
        return stats.snapshot(self.owner.pk, start, end)

    def test_private_scope_deduplication_exclusions_and_deletion(self):
        first = self.enroll()
        other = self.enroll(plate="SECOND")
        unrelated = self.enroll(plate="THIRD")
        self.selection.vehicles.remove(unrelated)
        # Even a malformed selection cannot include someone else's vehicle.
        alien = self.enroll(owner=account("jacob"))
        distinct = self.enroll(stats.NYC)
        for vehicle in (first, other, unrelated, alien, distinct):
            Ticket.objects.create(
                vehicle=vehicle,
                number="HIDDEN" if vehicle in (unrelated, alien) else "PRIVATE",
                details=dict(
                    issue_day="2025-01-05",
                    description="FIRE HYDRANT ON PRIVATE STREET",
                    fine_cents=4500,
                    status="Adjudication dismissed",
                ),
            )
        report = self.read()
        self.assertEqual(report.data["counts"]["total"], 2)
        self.assertEqual(report.data["fines"]["total_cents"], 9000)
        self.assertEqual(
            report.data["categories"], {"top": "hydrant", "repeat": 2, "complete": True}
        )
        for marker in ("PRIVATE", "EXAMPLE", "HIDDEN", "syracuse", "2025-", str(first.pk)):
            self.assertNotIn(marker, json.dumps(report.data))
        self.selection.excluded.add(first.ticket_set.get())
        self.assertEqual(self.read().data["counts"]["total"], 1)
        distinct.delete()
        self.assertEqual(self.read().data["counts"]["total"], 0)
        self.assertEqual(stats.snapshot(account("third").pk, START, END).citations, {})

    def test_issuer_day_and_paid_in_full_charges_are_not_payment_receipts(self):
        vehicle = self.enroll()
        row = syracuse_portal.normalize_ticket(
            dict(
                ticket_number="SYR",
                issue_date="2025-01-11T03:15:00Z",
                tstatusid=19,
                violations=[dict(amount="45.10")],
                surcharges=[dict(amount="1.00")],
                uplifts=[dict(amount="2.00")],
            )
        )
        ticket = Ticket.objects.create(vehicle=vehicle, number="SYR", details=row)
        self.assertEqual(stats.day_of(ticket), END)
        data = self.read().data
        self.assertEqual(data["fines"]["highest_cents"], 4510)
        self.assertEqual(data["payments"]["paid_in_full_charges_cents"], 4810)
        self.assertIsNone(data["payments"]["total_cents"])
        self.assertFalse(data["payments"]["complete"])
        self.assertEqual(self.read(end=END - timedelta(days=1)).data["counts"]["total"], 0)

    def test_unobserved_and_unknown_dates_cannot_award_clean_streaks(self):
        self.assertFalse(self.read().complete)
        self.assertIsNone(self.read().data["streaks"]["current_days"])
        vehicle = self.enroll(observed=False)
        self.assertIsNone(self.read().data["streaks"]["longest_days"])
        MonitoringSpan.objects.create(vehicle=vehicle, started_at=BASELINE, through=THROUGH)
        Ticket.objects.create(vehicle=vehicle, number="missing", details={"issue_day": "invalid"})
        report = self.read()
        self.assertFalse(report.complete)
        self.assertIsNone(report.unknown_dates)
        self.assertEqual(report.data["counts"]["total"], 0)
        self.assertIsNone(report.data["counts"]["unknown_dates"])
        self.assertEqual(self.read(start=None).data["counts"]["unknown_dates"], 1)
        self.assertIsNone(report.data["streaks"]["longest_days"])

    def test_nyc_delay_late_ticket_correction_and_partial_money(self):
        vehicle = self.enroll(stats.NYC)
        vehicle.source_updated_at = THROUGH - timedelta(days=3)
        vehicle.save(update_fields=["source_updated_at"])
        report = self.read()
        self.assertTrue(report.delayed)
        self.assertFalse(report.complete)
        self.assertIsNone(report.data["streaks"]["current_days"])
        self.assertEqual(report.data["streaks"]["longest_days"], 7)
        vehicle.source_updated_at = THROUGH
        vehicle.save(update_fields=["source_updated_at"])
        details = nyc_finance.normalize(
            dict(
                summons_number="DEMO",
                issue_date="01/04/2025",
                violation="EXPIRED METER",
                fine_amount="80",
                payment_amount="15.50",
                amount_due="0",
            )
        )
        ticket = Ticket.objects.create(vehicle=vehicle, number="DEMO", details=details)
        report = self.read()
        self.assertTrue(report.complete)
        self.assertEqual(report.data["payments"]["total_cents"], 1550)
        self.assertEqual(report.data["streaks"]["current_days"], 6)
        ticket.details.update(issue_day="2025-01-08", fine_cents=9000)
        ticket.save()
        self.assertEqual(self.read().data["streaks"]["current_days"], 2)
        Ticket.objects.create(vehicle=vehicle, number="SECOND", details={"issued_on": "2025-01-10"})
        data = self.read().data
        self.assertTrue(data["counts"]["complete"])
        self.assertFalse(data["fines"]["complete"])
        self.assertEqual(data["fines"]["total_cents"], 9000)
        self.assertFalse(data["payments"]["complete"])
        self.assertEqual(data["payments"]["total_cents"], 1550)
        self.assertEqual(data["streaks"]["current_days"], 0)

    def test_dc_disappearance_and_balance_cannot_imply_payment(self):
        vehicle = self.enroll("us-dc-washington")
        Ticket.objects.create(
            vehicle=vehicle,
            number="DC",
            details=dict(issued_on="2025-01-03", balance_cents=0, status="No balance due"),
        )
        reconcile(vehicle, [])
        data = self.read().data
        self.assertEqual(data["counts"]["total"], 1)
        for name in ("fines", "payments"):
            self.assertFalse(data[name]["complete"])
            self.assertIsNone(data[name]["total_cents"])

    def test_failures_and_missed_checks_break_all_vehicles_combined_streak(self):
        self.enroll()
        vehicle = self.enroll(plate="SECOND")
        self.assertEqual(self.read().data["streaks"]["longest_days"], 10)
        stats.record_check(vehicle, THROUGH, success=False)
        self.assertFalse(self.read().complete)
        self.assertIsNone(self.read().data["streaks"]["current_days"])
        stats.record_check(vehicle, THROUGH + timedelta(minutes=2))
        stats.record_check(vehicle, THROUGH + timedelta(minutes=2))
        self.assertEqual(MonitoringSpan.objects.filter(vehicle=vehicle).count(), 2)
        report = self.read()
        self.assertFalse(report.complete)
        self.assertEqual(report.data["streaks"]["longest_days"], 9)
        self.assertEqual(report.data["streaks"]["current_days"], 1)
        stats.record_check(vehicle, THROUGH + timedelta(hours=1))
        stats.record_check(vehicle, THROUGH + timedelta(hours=4))
        self.assertEqual(MonitoringSpan.objects.filter(vehicle=vehicle).count(), 3)
        with patch("core.friends.coverage.timezone.now", return_value=THROUGH + timedelta(hours=7)):
            self.assertIsNone(self.read().data["streaks"]["current_days"])

    def test_start_boundaries_and_empty_history(self):
        self.assertIsNone(self.read(start=None).start)
        vehicle = self.enroll()
        Ticket.objects.create(
            vehicle=vehicle, number="EARLIER", details={"issued_on": "2024-12-01"}
        )
        self.assertEqual(self.read().data["counts"]["total"], 0)
        self.assertEqual(self.read(start=None).data["counts"]["total"], 1)
        self.assertFalse(self.read(start=None).complete)
        self.assertFalse(self.read(start=END, end=START).complete)

    def test_award_calculator_reuses_inputs_only_within_one_read(self):
        first = self.enroll()
        self.enroll(plate="SECOND")
        self.enroll(plate="THIRD")
        old = THROUGH - timedelta(days=3)
        for idx, stamp in enumerate((old, THROUGH)):
            Ticket.objects.create(
                vehicle=first,
                number=str(idx),
                details={"issued_at": stamp.isoformat(), "fine_cents": 100},
            )
        compute = stats.calculator()
        # The number of database reads does not grow with the number of vehicles or periods.
        with self.assertNumQueries(5):
            self.assertEqual(compute(self.owner.pk, START, END).data["counts"]["total"], 2)
            self.assertEqual(compute(self.owner.pk, START, old.date()).data["counts"]["total"], 1)
            self.assertEqual(
                compute(self.owner.pk, old.date(), END).data["fines"]["total_cents"], 200
            )
        self.selection.vehicles.clear()
        fresh = stats.calculator()
        self.assertEqual(fresh(self.owner.pk, START, END).citations, {})
