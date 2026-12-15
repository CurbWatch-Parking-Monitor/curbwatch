"""Exercise both map packaging modes and release checks entirely offline."""
import gzip
import hashlib
import json
import sqlite3
import tempfile
import unittest
import zlib
from pathlib import Path
from unittest.mock import patch

import build_street_index as maps
import upload_testflight as release


class StreetIndexTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.host = root / "public"
        self.seeds = root / "backend/seeds"
        self.seeds.mkdir(parents=True)
        self.output = root / "streets.sqlite"
        local = root / "ios/CurbWatch/Resources/syracuse-risk.json"
        local.parent.mkdir(parents=True)
        blocks = [
            {"block": i, "from": "A", "to": "B", "lines": [[x, 41, x + 0.001, 41]]}
            for i, x in enumerate([-74.0, -73.9])
        ]
        city = {"version": 1, "timeZone": "America/New_York", "categories": [],
                "streets": [{"name": "5 AVE", "blocks": blocks}]}
        local.write_text(json.dumps(city))
        for seed in maps.REMOTE.values():
            (self.seeds / seed).write_bytes(gzip.compress(local.read_bytes()))
        for obj, name, value in [(maps, "ROOT", root), (release, "map_file", self.read)]:
            mock = patch.object(obj, name, value)
            mock.start()
            self.addCleanup(mock.stop)
        maps.publish(self.seeds, self.host)

    def read(self, name, limit):
        return (self.host / name).read_bytes()[:limit]

    def counts(self, revision):
        maps.build(self.output, revision)
        db = sqlite3.connect(self.output)
        try:
            self.assertEqual(db.execute("SELECT count(*) FROM directory").fetchone()[0], 1 + len(maps.REMOTE))
            self.assertEqual(db.execute("SELECT count(*) FROM named").fetchone()[0], 2 * (1 + len(maps.REMOTE)))
            return dict(db.execute("SELECT city, count(payload.id) FROM tile LEFT JOIN payload USING(id) GROUP BY city"))
        finally:
            db.close()

    def test_release_requires_matching_data_and_host(self):
        offline = {maps.LOCAL: 2, **dict.fromkeys(maps.REMOTE, 2)}
        self.assertEqual(self.counts(""), offline)
        self.assertEqual(self.counts("0" * 64), offline)
        revision = release.hosted_map_revision()
        self.assertTrue(revision)
        self.assertEqual(self.counts(revision), {maps.LOCAL: 2, **dict.fromkeys(maps.REMOTE, 0)})
        for file in self.host.glob("*.cwmap"):
            self.assertEqual(hashlib.sha256(zlib.decompress(file.read_bytes(), -15)).hexdigest(), file.stem)

    def test_incomplete_or_corrupt_host_falls_back(self):
        catalog = self.host / "catalog.json"
        first = json.loads(catalog.read_text())["files"][0]
        file = self.host / (first + ".cwmap")
        file.write_bytes(b"corrupt")
        self.assertEqual(release.hosted_map_revision(), "")
        maps.publish(self.seeds, self.host)
        self.assertTrue(release.hosted_map_revision())
        file.unlink()
        self.assertEqual(release.hosted_map_revision(), "")
        catalog.write_text('{"files": ["bad"]}')
        self.assertEqual(release.hosted_map_revision(), "")

    def test_old_tiles_survive_updates(self):
        before = release.hosted_map_revision()
        files = list(self.host.glob("*.cwmap"))
        seed = self.seeds / next(iter(maps.REMOTE.values()))
        seed.write_bytes(gzip.compress(gzip.decompress(seed.read_bytes()).replace(b"5 AVE", b"9 AVE")))
        maps.publish(self.seeds, self.host)
        self.assertNotEqual(before, release.hosted_map_revision())
        self.assertTrue(all(file.exists() for file in files))
        self.assertTrue(all(self.counts(before).values()))
