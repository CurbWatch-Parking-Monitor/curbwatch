# CurbWatch releases

Publish a **stable GitHub Release** for a tag such as `v0.5.0` on a commit from
`main` that includes the [iOS workflow](../.github/workflows/ios.yml).
A tag push alone, a prerelease, a draft, a manual workflow run and a release edit
do not upload builds. Use a new version for each release.

The Linux job compares the release with the last successful `ios-testflight` deployment.
It checks the app, Xcode project, signing and build files and upload script. City seeds
are simulator fixtures. The uploader rejects archives that include a map seed, fixture
directory or legacy street database. Changes limited to tests, seeds, documentation,
the workflow or unrelated backend and web files skip both Mac jobs. The run summary explains the
decision. The next iOS build uses its own release tag, so version gaps are expected.

The first release builds automatically. A failed upload leaves pending changes for the
next release. If GitHub cannot return deployment history, retry the failed Linux job.

When a build is needed, GitHub runs the offline and simulator tests before signing.
Only the upload job uses the `ios-testflight` environment. The app version comes
from the tag without `v`. The build number is the iOS workflow run number and
attempt, for example `17.2` on the second attempt of run 17. Check the run summary
and then App Store Connect for processing, export compliance and tester access.
After fixing a failed upload, re-run the failed job from that release run.

## One-time setup for the Apple team

1. Confirm active Apple Developer Program membership, current agreements and the
   CurbWatch app record for `com.curbwatch.app`. The Xcode project lists team
   `YB7696R3VF`. CI uses the distribution profile's team. Enable Push Notifications
   on the explicit App ID before generating the profile.
2. Under **Users and Access → Integrations → App Store Connect API**, create a
   dedicated [team API key](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/)
   with the **Developer** role. The Account Holder may need to request API access.
   This role can upload builds and cannot submit an app version for review.
   Team keys apply to all apps on the team. Save the private key securely at download.
3. On the Mac holding the Apple Distribution private key, export the certificate
   **with its private key** as a password-protected `.p12`. Generate an
   [App Store Connect distribution profile](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile/)
   for CurbWatch using that certificate. Renew both before expiry.
4. In **App Store Connect → CurbWatch → TestFlight → Internal Testing**, create
   an [internal group](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)
   with **Enable automatic distribution** selected. Add the intended App Store
   Connect users with access to CurbWatch. Check existing groups for unintended
   recipients. CI does not create external groups or submit builds for beta review.
5. To let another team member handle public submissions, grant that person
   **App Manager** access to CurbWatch.

## GitHub environment

A repo admin should add these **environment secrets** under
[Settings → Environments](https://github.com/CurbWatch-Parking-Monitor/curbwatch/settings/environments)
→ **ios-testflight**. Use a secure password manager or enter the values directly.
Keep the environment restricted to tags matching `v*.*.*`. Only trusted release
maintainers should have permission to create those tags or change release workflows.
Never paste credentials in chat, issues or a commit.

| Environment secret | Value |
| --- | --- |
| `SENTRY_IOS_DSN` | HTTPS client DSN for the curbwatch-ios project |
| `ASC_KEY_ID` | App Store Connect team API key ID |
| `ASC_ISSUER_ID` | Team API issuer UUID |
| `ASC_PRIVATE_KEY` | Entire original `AuthKey_….p8` text including header and footer |
| `IOS_DISTRIBUTION_P12_BASE64` | Base64 of the distribution certificate and private key export |
| `IOS_DISTRIBUTION_P12_PASSWORD` | Password set during that export |
| `IOS_APPSTORE_PROFILE_BASE64` | Base64 of the matching `.mobileprovision` with production push |

From a trusted Mac, run one command at a time and paste the clipboard into the
corresponding secret field. Substitute your own file names.

```sh
base64 -i Distribution.p12 | pbcopy
base64 -i CurbWatch.mobileprovision | pbcopy
```

The workflow checks the Sentry client DSN before signing and verifies it in the
archive before upload. TestFlight installs report to **testflight** and App Store
installs report to **production**. See [Sentry monitoring](README.md#sentry-monitoring)
for local Xcode configuration. Uploads require no Apple Account password,
two-factor code, APNs server key or Sentry auth token.

## Manual public release

The workflow ends with a standard App Store Connect upload. Apple's **TestFlight
Internal Only** flag would prevent later submission of that same build.
After testing, choose the matching build and version in App Store Connect,
complete the store metadata and select **Manually release this version** before
[submitting for review](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app/).
After approval, use **Release This Version** when ready. Repeat the manual
release selection for each version. No public release or review submission runs in CI.
