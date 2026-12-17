import base64
import gzip
import json
from hashlib import sha256
from unittest.mock import patch

from django.test import TestCase, override_settings
from rest_framework.test import APIClient

from core import atlas
from core.activity import compile_windows, window_activity
from core.archive import synchronize
from core.models import Block, City, MapChange
from core.providers import syracuse
from core.snapshots import prepare, publish

from .test_api import API, CACHE, CODE, PROFILE, fixture
from .test_archive import feature, mock_feed, records


@override_settings(CACHES=CACHE)
class AtlasTests(TestCase):
    def setUp(self):
        publish(CODE, prepare(CODE, fixture()))

    def test_no_anonymous_map_or_external_health_data(self):
        client = APIClient()
        city = "cities/" + CODE + "/"
        for path in [
            "cities/",
            "streets/leaderboards/",
            "maps/catalog/",
            city + "blocks/",
            city + "snapshot/",
            city + "blocks/key/activity/",
        ]:
            self.assertEqual(client.get(API + path).status_code, 401, path)
        for path in ["streets/nearby/", city + "nearest/"]:
            self.assertEqual(client.post(API + path, {}, format="json").status_code, 401, path)
        for path in ["/maps/v1/catalog.json", "/maps/v1/" + "0" * 64 + ".cwmap", "/health/"]:
            self.assertEqual(
                client.get(path, HTTP_X_FORWARDED_FOR="192.0.2.1").status_code, 404, path
            )

    def test_catalog_and_files_require_matching_login_even_on_cache_hit(self):
        client = APIClient()
        token = client.post(API + "auth/signup/", PROFILE, format="json").json()["token"]
        auth = {"HTTP_AUTHORIZATION": "Bearer " + token}
        catalog = client.get(API + "maps/catalog/", **auth)
        self.assertEqual(catalog.status_code, 200)
        file = catalog.json()["cities"][0]["files"][0]
        path = "maps/files/" + file["hash"] + "/"
        for prefix in (API, API + "web/"):
            for name in ("maps/catalog/", path):
                self.assertIn(
                    client.get(prefix + name, HTTP_IF_NONE_MATCH=catalog["ETag"]).status_code,
                    (401, 403),
                )
        self.assertIn(client.get(API + "web/maps/context/region/").status_code, (401, 403))
        self.assertEqual(
            client.get(
                API + "maps/catalog/", HTTP_IF_NONE_MATCH=catalog["ETag"], **auth
            ).status_code,
            304,
        )
        data = gzip.decompress(client.get(API + path, **auth).content)
        self.assertEqual(sha256(data).hexdigest(), file["hash"])
        self.assertEqual(len(data), file["length"])
        runs = base64.b64decode(json.loads(data)[0]["blocks"][0]["windows"])
        self.assertEqual(sum(runs[::2]), 4200)
        client.post(API + "auth/logout/", **auth)
        self.assertEqual(client.get(API + path, **auth).status_code, 401)
        client.post(API + "web/auth/login/", PROFILE, format="json", secure=True)
        self.assertEqual(client.get(API + "web/" + path, secure=True).status_code, 200)
        self.assertEqual(client.get(API + "web/maps/context/region/", secure=True).status_code, 200)
        self.assertEqual(len(client.get(API + "web/bootstrap/", secure=True).json()["map_key"]), 64)

    def test_one_ticket_replay_correction_and_withdrawal(self):
        roads = [
            {
                "properties": {"STREET_NAM": name, "BLOCK": number},
                "geometry": {"type": "LineString", "coordinates": [[-76, 43], [-76.1, 43]]},
            }
            for name, number in [
                ("Example St", 100),
                ("Waverly Ave", 200),
                ("Waverly Ave", 300),
                ("Walnut Ave", 100),
            ]
        ]

        def poll(rows, version):
            with (
                mock_feed(rows, version),
                patch.object(syracuse, "fetch_streets", return_value=roads),
            ):
                synchronize(CODE, full=True)

        rows = records()
        poll(rows, 1)
        ids = list(Block.objects.order_by("id").values_list("id", flat=True))

        def check(edited, version, expected):
            before = City.objects.get().recomputed_at
            with (
                patch.object(atlas, "calculate", wraps=atlas.calculate) as compute,
                patch.object(
                    syracuse,
                    "index",
                    side_effect=AssertionError("Unnecessary street network rebuild"),
                ),
            ):
                poll(edited, version)
                self.assertCountEqual(
                    [(c.args[0].street, c.args[0].number) for c in compute.call_args_list], expected
                )
            after = City.objects.get().recomputed_at
            if expected:
                self.assertGreater(after, before)
            else:
                self.assertEqual(after, before)
            self.assertFalse(MapChange.objects.exists())
            self.assertEqual(list(Block.objects.order_by("id").values_list("id", flat=True)), ids)

        new = feature(10, "2026-01-29T14:15:00", "Issued", "234 Waverly Avenue")
        check(rows + [new], 2, [("Waverly Ave", 200)])
        revision = City.objects.get().revision
        check(rows + [new], 3, [])
        self.assertEqual(City.objects.get().revision, revision)
        new["attributes"]["status"] = "Paid"
        check(rows + [new], 4, [])
        another = feature(11, "2026-01-29T14:45:00", "Issued", "235 Waverly Avenue")
        check(rows + [new, another], 5, [])
        waverly = Block.objects.get(street="Waverly Ave", number=200)
        self.assertEqual(waverly.tickets, 2)
        self.assertEqual(list(waverly.evidence["hours"].values()), [2])
        self.assertEqual(max(City.objects.get().atlas["insights"]["grid"]), 1)
        check(rows + [new], 6, [])
        new["attributes"]["location"] = "123 Walnut Avenue"
        check(rows + [new], 7, [("Waverly Ave", 200), ("Walnut Ave", 100)])
        check(rows, 8, [("Walnut Ave", 100)])
        self.assertEqual(Block.objects.get(street="Walnut Ave").tickets, 0)

    def test_file_replacement_preserves_unchanged_rows(self):
        source = fixture()
        source["streets"][0]["blocks"][1].update(tickets=1, cats=[[0, 1]], slots=[[0, 1]])
        before = list(Block.objects.order_by("pk").values_list("pk", flat=True))
        with patch.object(atlas, "calculate", wraps=atlas.calculate) as compute:
            publish(CODE, prepare(CODE, source))
            self.assertEqual([call.args[0].number for call in compute.call_args_list], [200])
        self.assertEqual(before, list(Block.objects.order_by("pk").values_list("pk", flat=True)))

    def test_packed_counts_and_weekday_peaks(self):
        slots = {str(24 * d + 14): 63 for d in range(5)} | {"167": 3, "0": 5, "1": 5}
        for end in range(7):
            packed = compile_windows(slots, 52, end)
            for i in range(168):
                for count in range(1, 26):
                    expected = window_activity(slots, 52, end, i // 24, i % 24, count)[0]
                    self.assertEqual(packed[i * 25 + count - 1] & 63, expected)
            self.assertEqual(packed[(3 * 24 + 14) * 25] >> 6, 2)
            self.assertEqual(packed[(5 * 24 + 14) * 25], 0)
