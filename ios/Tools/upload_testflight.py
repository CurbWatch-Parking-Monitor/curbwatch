"""Sign and upload CurbWatch on a disposable GitHub-hosted Mac."""

import base64
import os
import plistlib
import re
import secrets
import shlex
import subprocess
import tempfile
from contextlib import contextmanager
from pathlib import Path

BUNDLE = "com.curbwatch.app"
REQUIRED = (
    "IOS_DISTRIBUTION_P12_BASE64",
    "IOS_DISTRIBUTION_P12_PASSWORD",
    "IOS_APPSTORE_PROFILE_BASE64",
    "ASC_KEY_ID",
    "ASC_ISSUER_ID",
    "ASC_PRIVATE_KEY",
    "SENTRY_IOS_DSN",
)


def run(*args, capture=False):
    # Never include the security command line (which contains passwords) in errors.
    result = subprocess.run(args, check=False, stdout=subprocess.PIPE if capture else None)
    if result.returncode:
        raise SystemExit(f"{args[0]} {args[1]} failed (exit {result.returncode})")
    return result.stdout


def export_options(profile):
    team = profile["TeamIdentifier"][0]
    entitlements = profile["Entitlements"]
    if (
        entitlements.get("application-identifier") != f"{team}.{BUNDLE}"
        or entitlements.get("aps-environment") != "production"
        or entitlements.get("get-task-allow")
        or "ProvisionedDevices" in profile
        or profile.get("ProvisionsAllDevices")
    ):
        raise SystemExit(f"Expected an App Store Connect profile for {BUNDLE} with production push.")
    return {
        "method": "app-store-connect",
        "destination": "upload",
        "teamID": team,
        "signingStyle": "manual",
        "signingCertificate": "Apple Distribution",
        "provisioningProfiles": {BUNDLE: profile["UUID"]},
        "manageAppVersionAndBuildNumber": False,
        "uploadSymbols": True,
    }


@contextmanager
def signing_keychain(directory, certificate, password):
    keychain = directory / "signing.keychain-db"
    unlock = secrets.token_hex(24)
    existing = shlex.split(run("security", "list-keychains", "-d", "user", capture=True).decode())
    run("security", "create-keychain", "-p", unlock, keychain)
    try:
        run("security", "set-keychain-settings", "-lut", "3600", keychain)
        run("security", "unlock-keychain", "-p", unlock, keychain)
        run("security", "import", certificate, "-k", keychain, "-P", password, "-T", "/usr/bin/codesign")
        certificate.unlink()
        run(
            "security",
            "set-key-partition-list",
            "-S",
            "apple-tool:,apple:,codesign:",
            "-s",
            "-k",
            unlock,
            keychain,
        )
        run("security", "list-keychains", "-d", "user", "-s", keychain, *existing)
        yield
    finally:
        try:
            run("security", "list-keychains", "-d", "user", "-s", *existing)
        finally:
            run("security", "delete-keychain", keychain)


def upload(directory, credentials):
    certificate = directory / "distribution.p12"
    certificate.write_bytes(base64.b64decode(credentials["IOS_DISTRIBUTION_P12_BASE64"]))
    source = directory / "app.mobileprovision"
    source.write_bytes(base64.b64decode(credentials["IOS_APPSTORE_PROFILE_BASE64"]))
    profile = plistlib.loads(run("security", "cms", "-D", "-i", source, capture=True))
    options = export_options(profile)
    options_file = directory / "ExportOptions.plist"
    options_file.write_bytes(plistlib.dumps(options))
    profiles = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
    profiles.mkdir(parents=True, exist_ok=True)
    installed = profiles / (profile["UUID"] + ".mobileprovision")
    version, build = os.environ["VERSION"], os.environ["BUILD"]
    archive = directory / "CurbWatch.xcarchive"
    dsn = credentials["SENTRY_IOS_DSN"]

    with signing_keychain(directory, certificate, credentials["IOS_DISTRIBUTION_P12_PASSWORD"]):
        with installed.open("xb") as destination:
            destination.write(source.read_bytes())
        try:
            run(
                "xcodebuild",
                "archive",
                "-quiet",
                "-project",
                "CurbWatch.xcodeproj",
                "-scheme",
                "CurbWatch",
                "-configuration",
                "Release",
                "-destination",
                "generic/platform=iOS",
                "-archivePath",
                archive,
                "CODE_SIGN_STYLE=Manual",
                "CODE_SIGN_IDENTITY=Apple Distribution",
                "DEVELOPMENT_TEAM=" + options["teamID"],
                "PROVISIONING_PROFILE_SPECIFIER=" + profile["UUID"],
                "MARKETING_VERSION=" + version,
                "CURRENT_PROJECT_VERSION=" + build,
                "SENTRY_IOS_DSN=" + dsn,
                "SENTRY_ENVIRONMENT=testflight",
            )
            app = archive / "Products/Applications/CurbWatch.app/Info.plist"
            forbidden = {"syracuse-risk.json", "streets.sqlite", "map-fixtures"}
            if any(item.name in forbidden for item in app.parent.rglob("*")):
                raise SystemExit("Unexpected map resources in the archive.")
            info = plistlib.loads(app.read_bytes())
            if (info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (
                BUNDLE,
                version,
                build,
            ):
                raise SystemExit("Archive does not match the expected app, version and build.")
            if info.get("SentryDSN", "") != dsn or info.get("SentryEnvironment") != "testflight":
                raise SystemExit("Unexpected Sentry configuration in the archive.")
            key = directory / "AuthKey.p8"
            key.write_text(credentials["ASC_PRIVATE_KEY"])
            run(
                "xcodebuild",
                "-exportArchive",
                "-archivePath",
                archive,
                "-exportOptionsPlist",
                options_file,
                "-exportPath",
                directory / "export",
                "-allowProvisioningUpdates",
                "-authenticationKeyPath",
                key,
                "-authenticationKeyID",
                credentials["ASC_KEY_ID"],
                "-authenticationKeyIssuerID",
                credentials["ASC_ISSUER_ID"],
            )
        finally:
            installed.unlink()


def main():
    missing = [name for name in REQUIRED if not os.environ.get(name)]
    if missing:
        raise SystemExit("Missing ios-testflight secrets: " + ", ".join(missing))
    # Keep raw credentials out of child processes, including Xcode build phases.
    credentials = {name: os.environ.pop(name) for name in REQUIRED}
    dsn = credentials["SENTRY_IOS_DSN"].strip()
    if not re.fullmatch(r"https://[a-zA-Z0-9_-]+@[a-zA-Z0-9.-]+/[0-9]+", dsn):
        raise SystemExit("Invalid SENTRY_IOS_DSN in ios-testflight.")
    credentials["SENTRY_IOS_DSN"] = dsn
    with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"]) as directory:
        upload(Path(directory), credentials)


if __name__ == "__main__":
    main()
