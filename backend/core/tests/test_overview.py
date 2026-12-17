import gzip
import json
from datetime import date, timedelta
from unittest.mock import patch

from django.core.cache import cache
from django.test import TestCase, override_settings
from redis.exceptions import ConnectionError
from rest_framework.test import APIClient

from core import overview
from core.activity import window_activity
from core.models import Block, City, User
from core.snapshots import prepare, publish

from .test_api import API, CACHE, CODE, fixture

FULL = dict(code=CODE, west=-76.2, south=42.9, east=-76, north=43.1, day=0, start=0, count=1)


@override_settings(CACHES=CACHE)
class OverviewTests(TestCase):
    def setUp(self):
        cache.clear()
        publish(CODE, prepare(CODE, fixture()))

    def test_gzip_is_shared_across_users_and_different_whole_city_views(self):
        url = API + "web/streets/overview/"
        client = APIClient()

        def visit(i, encoding):
            client.force_authenticate(User.objects.create(email=f"{i}@example.invalid"))
            response = client.post(
                url, FULL | {"west": -76.2 - i / 100}, format="json", HTTP_ACCEPT_ENCODING=encoding
            )
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response["Cache-Control"], "private, no-store")
            self.assertIn("Accept-Encoding", response["Vary"])
            return response

        with patch.object(overview, "_query", wraps=overview._query) as query:
            original = visit(1, "identity").json()
            built = visit(2, "gzip, br")
            self.assertEqual(json.loads(gzip.decompress(built.content)), original)
            hit = visit(3, "br, gzip")
            self.assertEqual(hit["Content-Encoding"], "gzip")
            self.assertEqual(hit.content, built.content)
            plain = visit(4, "gzip;q=0, identity")
            self.assertNotIn("Content-Encoding", plain)
            self.assertEqual(plain.json(), original)
            self.assertEqual(query.call_count, 2)
        client.force_authenticate(None)
        self.assertEqual(client.post(url, FULL, format="json").status_code, 401)

    def test_partial_views_never_touch_the_layer_cache(self):
        overview.layer(FULL)
        overview.layer(FULL)
        with patch.object(overview, "_shared") as shared:
            for north in (43.004, 43.005, 43.006):
                # Neither endpoint is in this box, but the first block crosses it.
                paths = overview.layer(FULL | {"south": 43.003, "north": north})
                self.assertEqual(paths["moderate"].count("M"), 1)
                self.assertFalse(paths["unrated"])
            shared.assert_not_called()

    def test_window_and_revision_are_part_of_the_identity(self):
        with patch.object(overview, "CACHE_SLOTS", 1):
            for start in (0, 5, 0):
                for _ in range(3):
                    result = overview.layer(FULL | {"start": start})
                    self.assertTrue(result["low" if start else "moderate"])
        data = fixture()
        data["streets"][0]["blocks"][0]["slots"] = [[0, 7]]
        publish(CODE, prepare(CODE, data))
        result = overview.layer(FULL)
        self.assertTrue(result["high"])
        self.assertFalse(result["moderate"])

    def test_concurrent_publish_retries_before_storing_a_layer(self):
        original = overview._query
        overview.layer(FULL)

        def replace_map(*args):
            result = original(*args)
            data = fixture()
            data["streets"][0]["blocks"].pop()
            publish(CODE, prepare(CODE, data))
            return result

        with patch.object(overview, "_query", side_effect=replace_map) as query:
            self.assertFalse(overview.layer(FULL)["unrated"])
            self.assertEqual(query.call_count, 2)

    def test_miss_when_redis_fails_or_the_layer_exceeds_its_budget(self):
        with patch.object(overview.cache, "get", side_effect=ConnectionError):
            expected = overview.layer(FULL)
        with (
            patch.object(overview, "MAX_BYTES", 1),
            patch.object(overview, "_query", wraps=overview._query) as query,
        ):
            for _ in range(3):
                self.assertEqual(overview.layer(FULL), expected)
            self.assertEqual(query.call_count, 3)

    def test_sql_matches_python_for_thresholds_and_overnight_windows(self):
        for weeks in (3, 4, 5, 7, 52):
            data = fixture()
            end = date(2026, 2, 4)
            data.update(
                weeks=weeks,
                coverageEnd=end.isoformat(),
                coverageStart=(end - timedelta(days=weeks * 7 - 1)).isoformat(),
            )
            block = data["streets"][0]["blocks"][0]
            block.update(tickets=weeks * 2, slots=[[0, 1]])
            publish(CODE, prepare(CODE, data))
            for days in {
                1,
                weeks // 4,
                (weeks + 3) // 4,
                weeks * 3 // 5,
                (weeks * 3 + 4) // 5,
                weeks,
            }:
                slots = {"0": (1 << days) - 1, "167": 2, "72": 1, "71": 2}
                Block.objects.filter(city_id=CODE, number=100).update(slots=slots, windows=b"")
                for day, start, count in [(0, 0, 1), (6, 23, 2), (2, 23, 25)]:
                    level = "unrated"
                    if weeks >= 4:
                        level = window_activity(slots, weeks, end.weekday(), day, start, count)[2]
                    paths = overview._query(City.objects.get(pk=CODE), (day, start, count), None)
                    self.assertEqual(paths[level].count("M"), 1 + (level == "unrated"))
