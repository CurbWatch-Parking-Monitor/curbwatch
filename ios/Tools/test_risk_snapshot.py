"""Offline checks for the data shipped to CurbWatch and the code that produces it."""

import json
import tempfile
import unittest
from datetime import date, datetime, timezone
from pathlib import Path
from unittest.mock import patch

import build_risk_snapshot as snapshot


class RiskSnapshotTests(unittest.TestCase):
    def test_bundled_history_fits_the_weekday_hour_masks(self):
        data = json.loads(snapshot.DEFAULT_OUT.read_text())
        weeks = data["weeks"]
        self.assertEqual(weeks, snapshot.WEEKS)
        start = date.fromisoformat(data["coverageStart"])
        end = date.fromisoformat(data["coverageEnd"])
        self.assertEqual((end - start).days + 1, weeks * 7)

        total = 0
        for street in data["streets"]:
            for block in street["blocks"]:
                with self.subTest(street=street["name"], block=block["block"]):
                    tickets = block.get("tickets", 0)
                    total += tickets
                    slots = block.get("slots", [])
                    self.assertEqual(bool(slots), tickets > 0)
                    self.assertEqual(len(dict(slots)), len(slots))
                    for slot, mask in slots:
                        self.assertTrue(0 <= slot < 7 * 24)
                        self.assertTrue(0 < mask < 1 << weeks)
                    self.assertLessEqual(sum(mask.bit_count() for _, mask in slots), tickets)
        self.assertGreater(total, 0)

    def test_builder_counts_dates_once_and_includes_all_outcomes_except_incomplete_day(self):
        street = {
            "properties": {"STREET_NAM": "Example St", "BLOCK": 100},
            "geometry": {"type": "LineString", "coordinates": [[-76, 43], [-76, 43.01]]},
        }

        def ticket(day, status="Paid"):
            issued = datetime(2026, 6, day, 9, tzinfo=timezone.utc)
            return {
                "issued_date": int(issued.timestamp() * 1000),
                "location": "123 Example Street",
                "status": status,
                "description": "Meter",
                "amount": 40,
            }

        # Two tickets on Monday the 8th share one bit. June 9 is still in progress.
        tickets = [ticket(1), ticket(2, "Dismissed"), ticket(3, "Void Approved"), ticket(8), ticket(8), ticket(9)]
        with (
            patch.object(snapshot, "fetch_streets", return_value=[street]),
            patch.object(snapshot, "fetch_tickets", return_value=tickets),
            tempfile.TemporaryDirectory() as directory,
        ):
            output = Path(directory) / "snapshot.json"
            snapshot.build(output)
            data = json.loads(output.read_text())

        self.assertEqual(data["coverageEnd"], "2026-06-08")
        block = data["streets"][0]["blocks"][0]
        self.assertEqual(block["tickets"], 5)
        self.assertEqual(block["slots"], [[9, 0b11], [33, 1], [57, 1]])
