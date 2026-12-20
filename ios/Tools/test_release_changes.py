"""Check release decisions offline with a temporary Git history."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import release_changes as release


class DeploymentTests(unittest.TestCase):
    @patch("release_changes.subprocess.check_output")
    def test_first_release_builds(self, api):
        api.return_value = b"[]"
        self.assertTrue(release.needs_build(release.last_upload()))

    @patch("release_changes.subprocess.check_output")
    def test_failed_upload_does_not_advance_baseline(self, api):
        api.side_effect = [
            json.dumps([{"id": 2, "sha": "failed"}, {"id": 1, "sha": "uploaded"}]),
            "failure\nin_progress\n",
            "inactive\nsuccess\n",
        ]
        self.assertEqual(release.last_upload(), "uploaded")
        self.assertIn("environment=ios-testflight", api.call_args_list[0].args[0][2])

    @patch("release_changes.subprocess.check_output")
    def test_api_failure_stops_the_check(self, api):
        api.side_effect = subprocess.CalledProcessError(1, "gh")
        with self.assertRaises(subprocess.CalledProcessError):
            release.last_upload()


class ReleaseDiffTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(tmp.name)
        subprocess.run(["git", "init", "-q"], check=True)
        self.commit("ios/CurbWatch/App.swift")

    def commit(self, *files):
        for filename in files:
            path = Path(filename)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("fixture")
        subprocess.run(["git", "add", "-A"], check=True)
        subprocess.run([
            "git", "-c", "user.name=Test", "-c", "user.email=test@example.org",
            "commit", "--no-gpg-sign", "-qm", "fixture",
        ], check=True)

    def test_unrelated_releases_skip_both_mac_jobs(self):
        self.assertFalse(release.needs_build("HEAD"))
        self.commit("backend/core/admin.py", "web/index.html", "backend/seeds/buffalo.json.gz",
                    "backend/seeds/denver.json.gz", "ios/CurbWatch/Resources/syracuse-risk.json")
        self.commit("ios/README.md", "ios/CurbWatchTests/AppTests.swift", "ios/Tools/test_release_changes.py",
                    ".github/workflows/ios.yml")
        self.assertFalse(release.needs_build("HEAD~2"))

    def test_pending_app_changes_survive_a_backend_release(self):
        self.commit("ios/CurbWatch/Views/Map.swift")
        self.commit("backend/core/admin.py")
        self.assertTrue(release.needs_build("HEAD~2"))
        self.assertFalse(release.needs_build("HEAD~1"))

    def test_build_inputs_and_deletions(self):
        for path in ("ios/Support/Info.plist",
                     "ios/CurbWatch.xcodeproj/project.pbxproj",
                     "ios/Tools/upload_testflight.py", "ios/CurbWatch.entitlements"):
            with self.subTest(path=path):
                self.commit(path)
                self.assertTrue(release.needs_build("HEAD~1"))
        Path("ios/CurbWatch/App.swift").unlink()
        self.commit()
        self.assertTrue(release.needs_build("HEAD~1"))
