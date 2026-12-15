"""Synthetic Denver source exports and integrations. No vehicle lookups."""

import json
from datetime import UTC, datetime
from unittest.mock import patch

from django.core.cache import cache
from django.test import SimpleTestCase, override_settings
from rest_framework.test import APITestCase

from core.activity import activity
from core.admin_maps import BlockForm, ViolationForm, change_map
from core.archive import synchronize
from core.enrollment import monitoring_cities
from core.models import Block, City, PublicViolation, User, Vehicle
from core.providers import denver
from core.snapshots import prepare, publish

from .test_api import API, CACHE, PROFILE

CODE = denver.CODE
VERSIONS = dict.fromkeys((denver.STREETS, denver.SCHEDULES, denver.CITATIONS), 1797270514073)
ROAD = dict(
    attributes=dict(
        FULLNAME="E EXAMPLE AVE",
        FROMNAME="A ST",
        TONAME="B ST",
        HUNDBLKNUM=100,
        MASTERID=1223,
        SSSID="zone",
        NIGHTSWEEP=None,
    ),
    geometry={"paths": [[[-104.991, 39.740], [-104.989, 39.740]]]},
)
ZONE = dict(SSSID="zone", WEEK="2nd", DAYS="Tue-Fri", MONTHS="Apr-Nov")
TOTAL = dict(Year=2026, Citation_Type="Street Sweeping", Total_Citations=321)


def sample(road=ROAD, total=TOTAL):
    return denver.build([road], denver.schedules([ZONE]), [total], VERSIONS)


class DenverSource(SimpleTestCase):
    def test_latest_year_and_schedules(self):
        self.assertEqual(denver.cross_street("A ST/B ST/TRAFFIC SIGNAL"), "A ST / B ST")
        self.assertEqual(denver.cross_street(None), "")
        counts = denver.citywide([TOTAL, TOTAL | dict(Year=2025)], datetime(2026, 5, 1))
        self.assertEqual(counts, {"year": 2026, "categories": {"Street Sweeping": 321}})
        for bad in [TOTAL, TOTAL | dict(Year=2027), TOTAL | dict(Total_Citations=-1)]:
            with self.assertRaises(ValueError):
                denver.citywide([TOTAL, bad], datetime(2026, 5, 1))
        with self.assertRaises(ValueError):
            denver.schedules([ZONE, ZONE | dict(WEEK="1st")])
        for attrs, expected in [({"NIGHTSWEEP": "Yes"}, "Night sweeping"), ({"SSSID": None}, None)]:
            road = ROAD | {"attributes": ROAD["attributes"] | attrs}
            self.assertEqual(sample(road)["streets"][0]["blocks"][0].get("sweeping"), expected)

    def test_rejects_incomplete_exports_and_changed_releases(self):
        for final in ([], [{"attributes": {"OBJECTID": 1}}]):
            with (
                patch.object(
                    denver,
                    "request",
                    side_effect=[
                        {"count": 2},
                        {"features": [{"attributes": {"OBJECTID": 1}}]},
                        {"features": final},
                    ],
                ),
                self.assertRaises(ValueError),
            ):
                list(denver.features(denver.STREETS, "MASTERID"))
        with (
            patch.object(denver, "revisions", side_effect=[VERSIONS, {}]),
            patch.object(
                denver,
                "features",
                side_effect=[[{"attributes": ZONE}], [{"attributes": TOTAL}], [ROAD]],
            ),
            self.assertRaisesRegex(ValueError, "changed"),
        ):
            denver.download()

    def test_never_encodes_block_ticket_history(self):
        for field in ("slots", "tickets", "weekdays", "fine", "cats"):
            data = sample()
            data["streets"][0]["blocks"][0][field] = 0
            with self.assertRaises(ValueError):
                prepare(CODE, data)
        for bad in [{"weeks": 1}, {"citywide": {"year": 2025, "categories": {"Meter": 1}}}]:
            with self.assertRaises(ValueError):
                prepare(CODE, sample() | bad)


@override_settings(CACHES=CACHE, ENABLE_CHECKS=True)
class DenverIntegration(APITestCase):
    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        publish(CODE, prepare(CODE, sample()))

    def test_map_and_lookup_boundaries(self):
        data = self.client.get(API + "cities/").json()["results"][0]
        self.assertFalse(data["ticket_checks"])
        self.assertNotIn(CODE, monitoring_cities())
        self.assertEqual(data["summary"]["granularity"], "citywide")
        self.assertEqual(data["summary"]["scheduled_blocks"], 1)
        point = dict(latitude=39.74, longitude=-104.99)
        area = self.client.post(API + "streets/nearby/", point, format="json").json()
        self.assertEqual(area["code"], CODE)
        snapshot = area["snapshot"]
        self.assertEqual(snapshot["version"], 3)
        self.assertEqual(snapshot["citywide"], sample()["citywide"])
        entry = snapshot["streets"][0]["blocks"][0]
        self.assertEqual(entry["sweeping"], "2nd week · Tue-Fri · Apr-Nov")
        self.assertNotIn("tickets", entry)
        block = Block.objects.get()
        for month, hour in ((1, 17), (7, 18)):
            result = activity(block, datetime(2026, month, 2, 0, tzinfo=UTC))
            self.assertEqual(result["start_hour"], hour)
            self.assertIsNone(result["chance"])
            self.assertEqual(result["level"], "insufficient_data")
        self.client.force_authenticate(User.objects.create_user(**PROFILE))
        bounds = dict(code=CODE, west=-105, east=-104.98, north=39.75, south=39.73)
        viewport = self.client.post(API + "web/streets/viewport/", bounds, format="json")
        self.assertEqual(viewport.json()["snapshot"], snapshot)
        response = self.client.post(
            API + "vehicles/",
            dict(city=CODE, plate="TEST", state="CO", confirmed=True),
            format="json",
        )
        self.assertEqual(response.status_code, 400)
        self.assertFalse(Vehicle.objects.exists())

    def test_editing_a_schedule_keeps_counts_consistent(self):
        city = City.objects.get()
        block = Block.objects.get()
        item = json.loads(bytes(city.snapshot))["streets"][0]["blocks"][0]
        del item["sweeping"]
        form = BlockForm(
            data=dict(city=CODE, street=block.street, block_data=json.dumps(item)), instance=block
        )
        self.assertTrue(form.is_valid(), form.errors)
        edited = form.save()
        change_map(city, form.snapshot, old=form.old, new=edited, item=item)
        city.refresh_from_db()
        self.assertEqual(city.summary["scheduled_blocks"], 0)
        self.assertEqual(city.summary["citywide"], sample()["citywide"])
        invalid = ViolationForm(data=dict(city=CODE, feature='{"attributes":{"id":1}}'))
        self.assertIn("city", invalid.errors)

    def test_refresh_preserves_keys_and_keeps_totals_out_of_ticket_archive(self):
        key = Block.objects.get().key
        data = sample(total=TOTAL | dict(Total_Citations=400))
        with patch.object(denver, "download", return_value=(data, VERSIONS)):
            summary = synchronize(CODE)
        self.assertEqual(summary["citywide"]["categories"]["Street Sweeping"], 400)
        self.assertEqual(Block.objects.get().key, key)
        self.assertFalse(PublicViolation.objects.exists())
        revision = City.objects.get().revision
        with (
            patch.object(denver, "revisions", return_value=VERSIONS),
            patch.object(denver, "features") as fetch,
        ):
            synchronize(CODE)
            fetch.assert_not_called()
        with (
            patch.object(denver, "download", return_value=(data | {"weeks": 1}, VERSIONS)),
            self.assertRaises(ValueError),
        ):
            synchronize(CODE, full=True)
        self.assertEqual(City.objects.get().revision, revision)
        missing = sample(ROAD | {"attributes": ROAD["attributes"] | {"SSSID": None}})
        with (
            patch.object(denver, "download", return_value=(missing, VERSIONS)),
            self.assertRaisesRegex(ValueError, "sweeping coverage"),
        ):
            synchronize(CODE, full=True)
        self.assertEqual(City.objects.get().revision, revision)
