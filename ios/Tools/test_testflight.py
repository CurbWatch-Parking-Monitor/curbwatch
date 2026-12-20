"""Exercise the upload boundary with synthetic credentials and no Apple services."""

import base64
import os
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import upload_testflight as release


class TestFlightTests(unittest.TestCase):
    def setUp(self):
        self.profile = {
            "UUID": "test-profile",
            "TeamIdentifier": ["TEAM"],
            "Entitlements": {
                "application-identifier": "TEAM.com.curbwatch.app",
                "aps-environment": "production",
                "get-task-allow": False,
            },
        }

    def test_reject_unrelated_development_adhoc_and_enterprise_profiles(self):
        for change in (
            {"application-identifier": "TEAM.other"},
            {"aps-environment": "development"},
            {"get-task-allow": True},
        ):
            with self.subTest(change=change), self.assertRaises(SystemExit):
                release.export_options(
                    {**self.profile, "Entitlements": {**self.profile["Entitlements"], **change}}
                )
        for change in ({"ProvisionedDevices": ["device"]}, {"ProvisionsAllDevices": True}):
            with self.subTest(change=change), self.assertRaises(SystemExit):
                release.export_options({**self.profile, **change})

    def test_missing_secrets_stop_before_signing(self):
        with patch.dict(os.environ, {}, clear=True), patch.object(release, "run") as run:
            with self.assertRaisesRegex(SystemExit, "ASC_PRIVATE_KEY"):
                release.main()
            run.assert_not_called()

    def exercise_upload(self, home, wrong_build=False, wrong_dsn=False, seed=False):
        calls = []
        env = {name: base64.b64encode(b"fixture").decode() for name in release.REQUIRED}
        env.update(VERSION="0.5.0", BUILD="17.2", RUNNER_TEMP=str(home))
        dsn = "https://example@ingest.invalid/1"
        env["SENTRY_IOS_DSN"] = dsn
        profile = home / "Library/Developer/Xcode/UserData/Provisioning Profiles/test-profile.mobileprovision"

        def fake_run(tool, operation, *args, capture=False):
            calls.append(operation)
            self.assertFalse(set(release.REQUIRED).intersection(os.environ))
            if operation == "cms":
                return plistlib.dumps(self.profile)
            if operation == "list-keychains" and capture:
                return b'"login.keychain-db"'
            if operation == "archive":
                self.assertTrue(profile.exists())
                self.assertIn("MARKETING_VERSION=0.5.0", args)
                self.assertIn("CURRENT_PROJECT_VERSION=17.2", args)
                self.assertIn("SENTRY_IOS_DSN=" + dsn, args)
                self.assertIn("SENTRY_ENVIRONMENT=testflight", args)
                self.assertNotIn("SENTRY_IOS_DSN", os.environ)
                archive = args[args.index("-archivePath") + 1]
                app = archive / "Products/Applications/CurbWatch.app"
                app.mkdir(parents=True)
                if seed:
                    (app / "syracuse-risk.json").touch()
                (app / "Info.plist").write_bytes(
                    plistlib.dumps(
                        {
                            "SentryDSN": "" if wrong_dsn else dsn,
                            "SentryEnvironment": "testflight",
                            "CFBundleIdentifier": release.BUNDLE,
                            "CFBundleShortVersionString": "0.5.0",
                            "CFBundleVersion": "1" if wrong_build else "17.2",
                        }
                    )
                )
            if operation == "-exportArchive":
                options = plistlib.loads(args[args.index("-exportOptionsPlist") + 1].read_bytes())
                self.assertEqual(options["method"], "app-store-connect")
                self.assertEqual(options["destination"], "upload")
                self.assertFalse(options["manageAppVersionAndBuildNumber"])
                self.assertFalse(options.get("testFlightInternalTestingOnly"))
                self.assertEqual(options["provisioningProfiles"], {release.BUNDLE: "test-profile"})
                self.assertEqual(
                    args[args.index("-authenticationKeyPath") + 1].read_text(), env["ASC_PRIVATE_KEY"]
                )

        with (
            patch.dict(os.environ, env),
            patch.object(Path, "home", return_value=home),
            patch.object(release, "run", fake_run),
        ):
            if seed:
                with self.assertRaisesRegex(SystemExit, "Unexpected map resources"):
                    release.main()
            elif wrong_dsn:
                with self.assertRaisesRegex(SystemExit, "Unexpected Sentry configuration"):
                    release.main()
            elif wrong_build:
                with self.assertRaisesRegex(SystemExit, "Archive does not match"):
                    release.main()
            else:
                release.main()
        self.assertEqual(calls.count("-exportArchive"), 0 if wrong_build or wrong_dsn or seed else 1)
        self.assertEqual(calls[-1], "delete-keychain")
        self.assertFalse(any(p.is_file() for p in home.rglob("*")))

    def test_upload_preserves_tested_build_and_cleans_up(self):
        with tempfile.TemporaryDirectory() as home:
            self.exercise_upload(Path(home))

    def test_missing_or_invalid_dsn_stops_before_signing(self):
        for value in ("", " ", "not-a-dsn", "https://key:secret@ingest.invalid/1"):
            env = dict.fromkeys(release.REQUIRED, "fixture")
            env["SENTRY_IOS_DSN"] = value
            with self.subTest(value=value), patch.dict(os.environ, env, clear=True), patch.object(release, "run") as run:
                with self.assertRaisesRegex(SystemExit, "SENTRY_IOS_DSN"):
                    release.main()
                run.assert_not_called()

    def test_missing_archived_dsn_aborts_and_cleans_up(self):
        with tempfile.TemporaryDirectory() as home:
            self.exercise_upload(Path(home), wrong_dsn=True)

    def test_wrong_build_aborts_and_cleans_up(self):
        with tempfile.TemporaryDirectory() as home:
            self.exercise_upload(Path(home), wrong_build=True)


    def test_archive_with_packaged_maps_aborts_before_export(self):
        with tempfile.TemporaryDirectory() as home:
            self.exercise_upload(Path(home), seed=True)
