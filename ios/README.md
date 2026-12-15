# CurbWatch for iPhone

Native SwiftUI app (iOS 26+, Liquid Glass). The [mobile API](../backend/API.md) lives at https://api.curbwatch.io/api/v1/.

## Open and run

1. Open `ios/CurbWatch.xcodeproj` in Xcode 27.
2. Pick an iPhone 18 Pro or iPhone Duo simulator and press Run.
3. To test outside Syracuse, set a simulated location in Syracuse (Features ▸ Location ▸ Custom:
   `43.04162, -76.13550` is the 100 block of Marshall St), or choose **Continue offline** and tap **Explore Syracuse**.
4. To try Vehicles with sample data, add the launch argument `-CWVehiclesDemo list` (or `vehicle`,
   `plate`, `ticket`, `corner`, `add`, `scan`, `empty`), optionally with `-CWVehiclesDemoSize full`.
   Debug builds only: the samples live in a throwaway file, and nothing is sent to Syracuse's site
   (`VehiclesDemo`).

`project.yml` is the source of truth for the Xcode project. Sources are synced folders, so files you
add in Xcode need no project changes. If you edit `project.yml`, run `xcodegen` in `ios/`.

To run on your own iPhone, choose your team under Signing & Capabilities.

## Pull request checks

Linux runs the offline tests on PRs that change iOS files or the iOS workflow.
Markdown-only changes skip these tests. To request simulator coverage and an
unsigned Release build on a Mac, mark a draft PR **Ready for review** or add
the `run-ios` label to a non-draft PR. For a PR opened directly for review,
use the label. A new commit cancels stale checks and runs Linux tests only.
Remove and reapply the label to test the updated commit.

Merging to main does not repeat the checks. The merge queue tests relevant
changes, and **Actions → iOS → Run workflow** requests a full check on demand.
Stable releases run simulator tests before building the signed archive.
A simulator run with no passing tests fails. The job summary reports test counts and the
`CurbWatch.xcresult` artifact retains results and coverage for seven days.

Run the checks from the repository root with Python 3.10+ and Xcode 27 on a Mac.

```sh
python3 -m unittest discover -s ios/Tools -v
cd ios
xcodebuild test -project CurbWatch.xcodeproj -scheme CurbWatch \
  -destination 'platform=iOS Simulator,name=iPhone Duo,OS=latest' \
  -parallel-testing-enabled NO -enableCodeCoverage YES
xcodebuild build -project CurbWatch.xcodeproj -scheme CurbWatch \
  -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

## Product analytics

Signed-in product observations use [Analytics.swift](CurbWatch/App/Analytics.swift) and the [client event contract](../docs/analytics/events-v1.schema.json). The account is verified before the queue is bound. Offline guests and local-only stays have no parking events. Only the occurrence minute and closed categories or bounded measurements are sent. Sign-out clears pending observations. The [privacy notice](../landing/privacy/index.html) describes this separately from Sentry. Review the product interaction, performance, coarse city and account linkage disclosures with each App Store release.

## TestFlight releases

A published stable GitHub Release for a `vX.Y.Z` tag on main runs the iOS checks and uploads
the signed build for internal testers. Public submission and release are manual.
See [TestFlight setup and release steps](TESTFLIGHT.md).

## Account and map integration

The signed-in app loads vehicles, tickets, settings, profile and current parking from the database. The Keychain holds the session credential, expiry and account ID. Sign-out clears in-memory account data.

Parking changes require database confirmation. A failed request can retry with the original stay ID on account reload or foregrounding the app. Pending changes stay in memory for that sign-in and clear on app termination or sign-out. The app shows only the confirmed pin. Check the account after any interrupted save.

After sign-in, the app opens the map as soon as the account loads. Earlier device records may have been shared across accounts. The app leaves those files untouched and never reads or uploads them. Only debug demos and tests can open explicit vehicle fixture files.

Nearby mode sends coordinates rounded to three decimal places for a 1 km map. The client requests another subset after moving 400 m or on a location update after 15 minutes. Turning Nearby off returns GPS matching to the bundled Syracuse data. Street search uses a separate on-device name directory for all covered cities. It opens one street at a time, with nearby blocks first. Address queries of at least three characters also go to Apple Maps with an optional regional hint. Selecting an address shows a pin and only reports risk for a matching street within 60 m. In builds with downloadable maps, moving to an uncached area requests public files by content hash. These requests can reveal the area being viewed. They contain no account token or GPS coordinates. Tapping a block outside the GPS area opens its local data and keeps the saved parking session and vehicle city separate. Locate returns to GPS.

### Denver, Colorado

With Nearby streets active, simulate downtown Denver (39.740, −104.990). Verify area or night sweeping guidance, the city address link and citywide ticket counts. No hourly estimate should appear. Check that saved stays use Mountain time. In Vehicles, verify the six Colorado links for five cities open without a plate or VIN and that no registration is enrolled for Denver.

### Boulder and Colorado Springs

Simulate Boulder (40.017, −105.279) and Colorado Springs (38.834, −104.823) with Nearby streets. Expect mapped blocks, Mountain time stays and no activity estimates. In Vehicles, verify street and garage tickets have separate Boulder forms. With a saved vehicle, verify copying the plate requires a tap. Only the Colorado Springs check button should request a one-time nCourt search. Test with synthetic responses. A review result should point back to the court without displaying a balance.

### Buffalo

Use Nearby streets in Buffalo for municipal street activity. When monitoring is available, a garage save enrolls the plate and state with BuffaloNYBillPay. Use Ticket monitoring to review enrollments and reported balances. The first successful check establishes a baseline. A missing ticket does not establish payment.

### New York City

With Nearby streets on, simulate Manhattan (40.754, -73.986), Brooklyn (40.687, -73.978), the Bronx (40.861, -73.891), Queens (40.749, -73.883) and Staten Island (40.641, -74.077). Check street labels, Queens address ranges, reporting dates, planned activity and saved spots. Switch to DC and back to offline Syracuse and verify that the correct Vehicles page opens.

Vehicles displays account history for NYC registrations. Settings → Ticket monitoring also opens that history regardless of location. To [enroll an NYC vehicle](../backend/README.md#new-york-city), select a registration state and license type and confirm authorization. Check multiple vehicles, unknown balances, failed checks and removal with test data. NYC publishes new tickets weekly. The official lookup link includes no identifiers.

### Montgomery County, Maryland

The Bethesda map shows weekday totals for matched streets. The county archive lacks reliable hour information. Settings → Ticket monitoring accepts a plate and registration state and opens paginated county history. The initial successful check establishes a baseline. Tickets may take up to seven days to appear.

### Washington, DC

With the [default backend](../backend/README.md#washington-dc), sign in, enable **Nearby streets** and simulate `38.898, -77.026`. Check the quadrant, coverage dates, cross-city search, planned activity and a saved stay. Move to Syracuse and back. An out-of-area stay should keep its pin and regain its activity when the same block returns. Switching Nearby off restores Syracuse search.

In DC, **Vehicles** includes Add and DC DMV services. Signed-in users can enter a plate and registration state there and authorize hourly checks. The server solves the image CAPTCHA through CapSolver; no API key ships in the app. The portal lists tickets currently due, and disappearing tickets are not automatically marked paid. The two DMV links also appear in account monitoring. They never include a saved plate. Saved Syracuse tickets are available explicitly through **View Syracuse vehicles**. Changing cities leaves account enrollments intact.

Signed-in drivers use **Save and Monitor** with or without a vehicle name. The registration state defaults to NY and License Type to PAS (passenger). Monitoring notifications default to on. Change them on the vehicle or in Settings → Ticket monitoring. Muting alerts keeps ticket history up to date. The save enrolls the plate in all eligible garage cities and leaves the draft available for retry on failure. Demo data stays local. Settings → Ticket monitoring manages individual enrollments. Use an Apple team and profile with Push Notifications enabled. Debug targets development and Release targets production. Match the backend APNs environment to the build. Local parking reminders work independently.

## What's built

### Accounts

- The first launch requires a CurbWatch account. Create one with first name, last name,
  email and password, or sign in with email and password. There is no guest mode.
- Sign-in and registration require separate checks for the Privacy Policy and Terms
  and Conditions. The reader uses bundled copies so both work offline. Acceptance
  dates and document versions are recorded on the account during sign-in.
- To update the copies from the website source, run `python3 Tools/import_legal.py origin/main`
  in `ios` after fetching the published release. Review the generated JSON and verify
  that both versions match the dates on the corresponding landing pages.
- **Forgot password?** uses `password-reset/` and `password-reset/confirm/` under the same
  auth URL. Email delivery must be enabled on the server. The eight-digit code expires
  in 15 minutes. After a reset all sessions end and the user signs in again.
- **Settings → Account → Delete account** requires the current password and an
  explicit confirmation. Deploy `POST /api/v1/auth/delete-account/` before releasing
  the client. Only HTTP 204 confirms deletion. A rejected password or unavailable
  endpoint leaves the session intact. HTTP 401 returns to sign-in without reporting
  a successful deletion.
- The app uses `signup/`, `login/`, `me/` and `logout/` under
  `https://api.curbwatch.io/api/v1/auth/`. It stores the returned session and its expiry
  in this device's Keychain. The foreground path checks the session before loading
  account data. The first read retries brief network and server failures twice.
  Sign-out cancels the read. Expired and revoked sessions return to sign-in.
  Opening the account requires a connection. Sign out from the Account section of Settings.
- `AccountTests` uses simulated responses and an isolated test Keychain item. It does
  not create accounts on the production service.

### Risk

- Finds the block you're on from GPS (same matching rules as the web app: 75 m reach, fixes worse
  than 60 m never pick a block on their own).
- When it can't tell which block you're on (intersections, weak GPS), it lists the closest blocks
  with their risk and lets you pick.
- Shows historical ticket activity for your whole stay (1, 2, 4, 8 or 12 hours), today's hour-by-hour
  pattern, a safer start time if there is one, typical fine and the most common violation.
- Slide a finger along the hour-by-hour chart to move its line to any hour and read that hour's
  record (for example "Ticketed on 4 of the last 52 Saturdays"); tap Now to go back. Only a
  sideways drag moves the line, so scrolling still works from the chart. The readout above it
  keeps a fixed height, so nothing below moves while you slide.
- The typical fine, the most common violation and the past year's tickets sit on cards shaped
  like what they are (`FactCards`): a torn receipt, a curbside sign in that rule's colour and a
  perforated parking ticket; on Parked, the historical rate sits under a meter's domed head. They
  share one height in a row, and stack when a card would be too narrow (small phones, larger
  text sizes).
- Pan or zoom anywhere in Bethesda, Syracuse, New York City or Washington, DC to see activity for the
  streets in view. Tap a street to check a block. Gray streets lack sufficient history.
  The map draws indexed tiles for one city at a time. When multiple coverage areas
  intersect the viewport, the closest city center wins. Outside coverage, only the base map appears.
  GPS and saved parking keep their own context when the camera crosses a city boundary.
- A confirmed block is remembered in memory for this session. Two reliable readings at
  least two seconds apart must be more than 125 m from the road plus the reported
  accuracy before a confirmed choice expires. Automatic matches use a shorter 55 m margin.
- Everything lives in one panel with collapsed, summary and full heights. When collapsed,
  the block stays in the header and its risk dial appears in the map's top-left corner.
  Street search and a street's blocks open inside that
  same panel, sliding in beside the rail. Typing opens the full panel. On narrow screens,
  selecting an address or an indexed block reveals the map at the middle height.
- Swipe right on search or a street's blocks to go back a page. The page follows your finger, so
  you can stop halfway and watch the page underneath; let go past a third of the way (or flick)
  to go back, otherwise it settles where it was.

### Parked

- "I Parked Here" saves the block, the time and how long you're staying (your GPS fix if it's
  good, otherwise the middle of the block). A car pin marks the spot; tap it to open Parked.
- A ring counts down the stay, with the time to leave by and what to expect: when ticketing on
  the block usually picks up during your stay, or that it should stay quiet. Add an hour, start
  again once time is up, or say you've left.
- While the panel is collapsed, the countdown and the time to leave by float in the map's
  top-leading corner (`ParkingTimerChip`). Opening the panel hides it, since the ring shows the
  same thing; tap it to open Parked.
- Tap Reminders to turn parking notifications off or choose a warning 5, 10, 15, 20 or 30
  minutes before your stay ends. The default is 15 minutes. Changes apply to the current
  stay and future stays. When enabled, you also get alerts before ticket activity picks up
  and when time runs out.
- The server keeps each manually saved stay. Extending
  updates the planned duration. Restarting creates a new stay. Only **I've Left** records a
  reported departure. An old pin is dismissed on launch or return a day after the timer ends.
  Locations distinguish GPS fixes from block midpoints.
- Returning from Settings restarts permitted location updates and restores future reminders for
  a running stay when notifications are re-enabled. Returning alone never asks for permission.

### Discover

- Tap the Discover tab, then **Leaderboards**. Compare the three most or least
  ticketed streets across cities or pick one city. Tap a card to open its blocks on the map.
  Swipe back to return to the same city and ranking.
- Each city contributes its latest seven complete days, which can differ across cities.
  Cards show the actual dates. Equal counts share a rank. For ties across cities, the
  combined list takes one street per city before taking a second from the same city.
  A zero is a count for a previously active street. These totals cannot measure how many
  people parked or whether a spot is legal.
- On opening Leaderboards, the app displays a dated **Weekly snapshot** while it
  requests `GET /api/v1/streets/leaderboards/`. A response with published weeks
  replaces the snapshot. The last successful response stays in memory across tab
  changes for five minutes. Refresh bypasses that timer. A network error, missing
  route or empty import keeps the last available board visible.
- The snapshot in `CurbWatch/Resources/weekly-streets.json` contains public counts,
  dates and ties only. It covers the seven days ending at each bundled map's
  coverage date. The initial export uses the municipal issuance feeds for
  [New York City](https://data.cityofnewyork.us/resource/pvqr-7yc4.json) (September 30, 2026),
  [Washington, DC](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Violations_Parking_2026/MapServer/9)
  (October 31, 2026) and
  [Syracuse](https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/Parking_Violations_2023_Present/FeatureServer/0)
  (December 9, 2026). Match addresses using the backend street keys, keep boroughs
  and quadrants, restrict NYC to supported parking codes across fiscal files,
  and count ties across all eligible mapped streets. Hourly map masks record
  presence only and cannot supply ticket totals.
- For future updates, publish the [weekly street totals](../backend/README.md#city-ticket-leaderboards)
  and export the public response for the cities in the app's map index. Check
  dates and run `StreetLeaderboardTests` before shipping. No network request
  is needed to build the app.

### Vehicles

- Save vehicles to your account. Each shows as a license-plate card with
  its balance owed and total paid, and its tickets newest first. Total paid adds up the recorded
  charges of tickets marked Paid in full; Syracuse's site doesn't itemize partial payments.
- **Add** opens the full-height form. The name is optional. An unnamed vehicle appears under its
  plate number. Saving returns to the vehicle list while the first scheduled check is pending.
- Add a plate by typing it or scanning it: the live camera (VisionKit) or a photo (Vision), read
  on the phone. A scanned plate needs the same text in two frames, and you confirm every
  character before enrolling it. The camera never guesses the state.
- Save and Monitor enrolls the registration before retrieving any tickets.
- Recent tickets shows five results across the garage. More reveals the complete history
  above Check Now. Plate state and license type open attached Liquid Glass menus. Each menu keeps its scroll position across screen updates until a selection changes.
- Turn on **Push alerts for monitored vehicles** in Settings or when saving a plate. After you allow notifications and this iPhone registers, **Send test push** appears in Settings only on TestFlight installs. The server checks monitored plates while the app is closed. A ticket push opens Vehicles. The test creates no tickets. Follow the [server setup and TestFlight checklist](../backend/README.md#apple-push-on-apollo-labs) before distributing a build.
- Turn on **Settings → Notifications → On-device ticket alerts** to refresh saved Syracuse history locally. Allow
  notifications when prompted. **Preview local alert** previews a banner without adding a ticket. Enabling both local and server checks may generate two alerts for the same change. This switch is independent of parking reminders. Tickets already
  present at the first successful check form the baseline. Each newly found ticket or change of status
  gets a local notification. Tap it to open the ticket. A balance edit alone stays silent.
- Opening Vehicles refreshes saved history last read at least an hour ago. With alerts on, CurbWatch
  also checks while active, on return, and during iOS Background App Refresh. iOS chooses when
  background checks run. A change is reported when observed, so a status that starts and ends
  between checks can be missed. Refresh reads the latest account history.
- All checks share the same queue. Tickets are merged by number and never deleted by a check.
  Pending on-device alerts wait in memory until iOS accepts them or the session ends. Turning alerts off
  clears unsent alerts. Removing a vehicle removes its pending alerts.
- Tap a ticket to see where it was written: CurbWatch matches the ticket's location text to the
  currently loaded Syracuse street data (`TicketLocator`) and draws the corner, block or street on the map. A pin
  appears only at a corner, and a place it can't match isn't mapped.
- **Privacy**. The account stores plates, states, license types and tickets. Only the worker sends enrolled plates to the portal. The direct client is a test fixture.

The subscription preview is hidden in Settings for early builds. To restore it, add
`CW_SUBSCRIPTION_PREVIEW` to the app target’s Active Compilation Conditions.

### Launch

- A splash draws the CurbWatch mark (`LaunchSplashView`, about 2.8 s): the Mustang glides in and
  brakes, its front wheel lights up, and the light leaves the wheel to trace the C. Where it
  passes the W's top-left tip it forks and writes the W, and the two lights meet again at the
  W's top-right tip, which sits on the same circle. A glint crosses the mark and it zooms away
  into the app. In light mode the C's trail cools from the gradient to the icon's navy behind
  the light, so each mode ends on its own icon. With Reduce Motion on, the mark just fades in
  and out.
- Debug builds play the same splash by default. To skip it in Xcode, open Edit Scheme →
  Run → Arguments, enable `-CWSkipSplash`, then run the app. Demo launches
  (`-CWVehiclesDemo`) always skip it.
- Release builds play it once per cold launch, in a window above the app's (`LaunchSplash`), since the
  panel is a sheet that would cover an overlay. The app loads beneath it. The launch screen is
  the splash's first colour (`LaunchBackground`), so nothing flashes in between.
- The Home Screen icon uses the light and dark designs in `Support/Branding`. The 1024 × 1024
  PNGs in `AppIcon.appiconset` extend the background into the corners so iOS can apply its mask.
  Run `swift Tools/render_app_icon.swift` from `ios/` to regenerate both icons.
- The outlines are the icon's own SVG paths (`CurbWatchMark`). Every frame is a function of
  time alone, with the beats in `SplashTimeline`.

### Layout

- Risk, Parked, Vehicles, Discover and Search share one native Liquid Glass
  `UITabBar`. UIKit draws the sliding selection. Search stays selected while
  browsing streets. Choose Risk to return to the dial.
- Standard iPhones keep a horizontal bar at the bottom in both orientations.
  The bottom sheet reserves space below its content for the tabs. On a Duo,
  the same bar runs vertically with upright icons on the right. It sits inside
  the folded panel's corner and beside the unfolded panel on the map.
- `RailLayer` positions the bar in window coordinates so the Duo's status
  column cannot push it inward. When the bottom sheet collapses, the bar
  slides below the screen. It stays mounted at full opacity and follows
  the sheet back up, reaching its resting position before medium height.
- The map has Profile and Locate in the upper right. On standard phones
  the controls stop receiving touches as the sheet covers them. Bug reports
  are available in Settings.
- The risk page sets the panel heights for every page. The summary ends above
  the horizontal tabs or level with the bottom of the vertical bar.
- The panel's backdrop is one solid colour at every height, a very dark gray in dark mode and an
  off-white in light mode, so it never shifts as the panel moves over the map. The system sheet's
  own response to touch is turned off (`PanelSheetGlass`): its glass would brighten under your
  finger and the sheet would swell a few points, lifting every gray in the panel as you drag.
- Collapsed, the panel's trailing controls (risk, Change, Park, time left, Find Car) sit in the
  middle of the bar, which is a little shorter than the header it shows.
- Layout follows the window, not the device, and folding mid-use keeps all state.

## How the risk number works

`Tools/build_risk_snapshot.py` downloads the last 52 weeks of Syracuse's public parking tickets and
the city's block-level street map, then stores, for every block and every weekday-hour, which of the
last 52 same-weekday dates had at least one ticket (a 52-bit mask). The historical activity rate for a stay is:

> dates with at least one ticket on this block during those hours ÷ 52

The percentage describes how often the block was ticketed. It cannot predict an individual
driver’s odds. A block needs at least one mapped ticket in the snapshot and four comparable
dates. A quiet hour on a block with history still shows 0%. Parking advice uses the current
Syracuse clock hour even in its last few minutes. Planned stays use the overlap rule.

Every issued ticket counts toward activity, including tickets later dismissed, voided or
successfully appealed. The [backend](../backend/core/activity.py) uses the same block-level
calculation. A date counts once across overlapping hours. The levels are low under 25%,
moderate from 25% to under 60%, and high from 60%.

The data ships inside the app (`CurbWatch/Resources/syracuse-risk.json`, under 1 MB), so the
Risk screen works offline. Refresh it with:

```sh
python3 ios/Tools/build_risk_snapshot.py
```

## Layout of the code

| Folder | What's in it |
| --- | --- |
| `CurbWatch/Model` | Data loading (`CityRiskMap`), risk math (`RiskEngine`), GPS-to-block matching (`BlockMatcher`), location (`LocationService`), parking session and reminders (`Parking`), screen state (`RiskModel`) |
| `CurbWatch/Model/Vehicles` | Saved vehicles (`VehicleStore`, `VehicleRecords`), the authenticated ticket history client (`AccountTicketHistory`, `PortalParser`), placing tickets on streets (`TicketLocator`), the scanner's plate filter (`PlateCandidates`) |
| `CurbWatch/Views` | The screen (`RiskHomeView`), the panel's state (`PanelModel`), its pages (`RiskPanel`, `StreetSearch`, `ParkedPage`, `DiscoverPage`) and rail (`PanelRail`), shared panel pieces (`PanelComponents`), dial, hourly chart, map |
| `CurbWatch/Views/Splash` | The launch splash: the mark's outlines and colours (`CurbWatchMark`), the animation (`LaunchSplashView`), its window (`LaunchSplash`) |
| `CurbWatch/Views/Vehicles` | The Vehicles pages (list, vehicle, ticket, Add a Vehicle, scanner), the plate card and shared rows |
| `CurbWatchTests` | Swift Testing tests for the risk math, matching, parking reminders, the ticket site client (against a stub, never the network), saved vehicles, ticket placement and the plate filter |
| `Tools` | Data snapshot builder and the light and dark app icon renderer |

## How the panel works

The panel is a system sheet that never dismisses, so dragging, snapping and the hand-off between
dragging and scrolling are the system's own. On iOS 27 it uses `presentationPlacement(.leading)` and
a 390-point width, which the system ignores on narrow screens. Its three heights are measured from
the content: the header alone (collapsed), the header plus the summary, and the full screen.
`PanelDetents` explains how measured heights reach the sheet. Only the risk page reports heights, so
switching pages never resizes the panel. MapKit keeps the Apple Maps logo and Legal link in the lower-left
corner of the exposed map. Insets use the panel’s resting sizes, so collapsing the panel frees
the space above it without updating the camera on every drag frame.

Xcode runs `Tools/build_street_index.py` using Python 3 from the project checkout. It reads
the Syracuse snapshot and the compressed NYC, DC, Colorado and Montgomery County snapshots under `../backend/seeds`.
Keep those files in the checkout. Rebuild after updating the snapshots. The read-only
SQLite directory includes all street names and the Syracuse map. Normal development
builds include compressed data for every city (about 18 MB total).

The TestFlight uploader checks the [map host](../backend/README.md#street-map-files)
before archiving. If the catalog and a sample file are available and the revision
matches the local snapshots, the index omits downloadable tiles. Otherwise the app keeps
all seven areas offline. To exercise the smaller build locally, publish a matching
catalog on the configured API host and pass its revision as `CW_HOSTED_MAP_REVISION`
to xcodebuild.

For NYC, DC, Colorado and Montgomery County, the smaller build retrieves just the tiles needed for the current
viewport, an opened street, a nearby block, or a saved parking spot. Visited areas
work offline while cached. The app verifies each decompressed tile against its
bundled SHA-256 and length. Unavailable data leaves gaps in the overlay. Public
map files use up to 48 MB of purgeable disk cache and a 24 MB memory cache target.

`StreetRenderer` draws a single MapKit overlay. For each requested tile, `StreetIndex` looks up
intersecting block bounds and reads geometry and hourly activity masks. Drawing is batched by
risk level, with no fixed block limit or zoom cutoff. The maps reflect the bundled reporting
periods. When Nearby is enabled, matching blocks use the refreshed data from the server.

## Notes for the Android port

The JSON snapshot is platform-neutral: Android can bundle the same file. The parts to port are
`RiskEngine.swift` (including `align`, which lines up dates when a stay crosses midnight) and
`BlockMatcher.swift`, plus `riskRise` and `ParkingReminders` in `Parking.swift` for the Parked
page. The tests in `CurbWatchTests` describe the expected behaviour. For the panel, Material 3's
`BottomSheetScaffold` with three anchored heights plays the same role as the sheet here, and a
`NavigationBar` along the bottom or `NavigationRail` on a foldable carries the five tabs.

For the splash, `CurbWatchMark.swift` holds the SVG path data and the circle the light follows
(centre 512, 512, radius 325 in the icon's 1024-unit space; the wheel at 53.1°, the W's tips at
218.7° and 321.1°, clockwise from three o'clock). `SplashTimeline` lists every beat in seconds,
and a Compose `Canvas` with `Path.addPath`, `PathMeasure` for the trimmed reveal strokes and a
`sweepGradient` for the cooling ink can redraw it frame for frame.

## Sentry monitoring

Open Settings from the profile icon and choose **Report a bug**
in Settings, to send a description through Sentry Feedback. Sending a report includes
the signed-in account’s ID, first and last names and sign-in email when available.
The feedback name and contact email let support follow up without asking for those
details again. The app attaches these fields only to the report and skips screenshots.
Builds without Sentry show the support email instead.

Use only the **curbwatch-ios** client DSN. For Run and Archive from Xcode, create
the ignored file `ios/Support/Monitoring.local.xcconfig` with a single line like this
and substitute the key, host and project ID from Sentry.

```xcconfig
SENTRY_IOS_DSN = https:/$()/example@ingest.invalid/1
```

The empty `$()` keeps Xcode from treating the double slash as a comment. Keep the
value out of source control and shared schemes. Ordinary builds without a DSN
can run offline. Archives require a valid client DSN. The bundled client DSN is
readable from the app. Never bundle an auth token.
Alternatively, `Tools/archive.sh` accepts the regular HTTPS URL in `SENTRY_IOS_DSN`
or an ignored `ios/.env.local` line of the form `SENTRY_IOS_DSN=...`.
A process environment variable overrides the bundled value. For example, to turn
monitoring off when launching an installed simulator build, run

```sh
SIMCTL_CHILD_SENTRY_IOS_DSN="" xcrun simctl launch --terminate-running-process booted com.curbwatch.app
```

Debug builds and simulators use **development**. On iPhone, Release builds
check `AppDistributor.current` at launch. TestFlight installs use **testflight**.
App Store installs use **production**, even when the same binary previously ran
in TestFlight. If iOS cannot identify the installer, the app uses the bundled
`SENTRY_ENVIRONMENT`. Release archives default to production. Pass
`SENTRY_ENVIRONMENT=testflight` for local beta archives.

The TestFlight workflow requires the encrypted `SENTRY_IOS_DSN` secret in the
`ios-testflight` environment. It sets the fallback to testflight and verifies
the archived DSN and environment before export. No Sentry auth token is
required for error reporting.

From `ios/`, `Tools/archive.sh "$PWD/build/CurbWatch.xcarchive"` creates an
archive without publishing. For production symbol uploads, also supply
`SENTRY_AUTH_TOKEN` and install the Sentry CLI. The script then uploads the
dSYMs to **curbwatch-ios**. The SDK derives releases from the bundle identifier,
version and build number.

Monitoring includes crashes, hangs, MetricKit diagnostics, API spans linked to Django,
response and transport counters, and server error logs. Trace and profiling-session
rates are each 100% in development and 10% in TestFlight and production. Only Debug development builds enable session replay. Release builds disable
both regular replay and replay on errors, including when installer detection fails. In development, text and images
are masked, with additional masks on maps, account, settings and vehicle screens.
Replay pauses during plate scanning. Touch recording and automatic network capture are disabled. Before distribution, verify
the masks on-device with synthetic data, especially during scanning and transitions,
and review privacy disclosures. Check the development project for a new trace and
use a test build detached from the debugger to verify crash reporting and symbols.
