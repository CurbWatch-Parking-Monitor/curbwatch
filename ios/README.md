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

For changes to `ios/` or its workflow, GitHub Actions tests the bundled risk data and snapshot
builder offline, runs the shared CurbWatch scheme with coverage, then builds an unsigned Release
for iPhone. The same checks run on relevant pushes to main, merge groups and manual runs.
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

## TestFlight releases

A published stable GitHub Release for a `vX.Y.Z` tag on main runs the iOS checks and uploads
the signed build for internal testers. Public submission and release are manual.
See [TestFlight setup and release steps](TESTFLIGHT.md).

## Account and map integration

Start with AccountView for sign-in, signup and password reset. The app keeps a session token in Keychain and restores the profile on foreground. Continue offline skips account setup. Settings → Account lets you return, sign out, and opt into ticket push. Local profile edits stay on the phone. Settings offers opt-in account storage for new parking records. Pending uploads are scoped to the original account and retry on foreground. Signing out revokes the session and leaves local records intact.

Nearby mode sends coordinates rounded to three decimal places for a 1 km map. The client requests another subset after moving 400 m or on a location update after 15 minutes. Search covers the returned blocks. Settings can switch back to bundled Syracuse data. Saved server blocks use stable keys across map changes.

### New York City

With Nearby streets on, simulate Manhattan (40.754, -73.986), Brooklyn (40.687, -73.978), the Bronx (40.861, -73.891), Queens (40.749, -73.883) and Staten Island (40.641, -74.077). Check street labels, Queens address ranges, reporting dates, planned activity and saved spots. Switch to DC and back to offline Syracuse and verify that the correct Vehicles page opens.

Vehicles displays account history for NYC registrations. Settings → Ticket monitoring also opens that history regardless of location. To [enroll an NYC vehicle](../backend/README.md#new-york-city), select a registration state and license type and confirm authorization. Check multiple vehicles, unknown balances, failed checks and removal with test data. NYC publishes new tickets weekly. The official lookup link includes no identifiers.

### Washington, DC

With the [default backend](../backend/README.md#washington-dc), sign in, enable **Nearby streets** and simulate `38.898, -77.026`. Check the quadrant, coverage dates, search limit, planned activity and a saved stay. Move to Syracuse and back. An out-of-area stay should keep its pin and regain its activity when the same block returns. Switching Nearby off restores the bundled Syracuse map.

In DC, **Vehicles** includes Add and DC DMV services. Signed-in users can enter a plate and registration state there and authorize hourly checks. The server solves the image CAPTCHA through CapSolver; no API key ships in the app. The portal lists tickets currently due, and disappearing tickets are not automatically marked paid. The two DMV links also appear in the regular garage and in account monitoring. They never include a saved plate. On-device Syracuse checks are available explicitly through **View Syracuse vehicles**. Changing cities leaves account enrollments intact.

Signed-in drivers use **Save and Monitor** for both cars and plate-only entries. The registration state defaults to NY and the NYC license type to PAS (passenger). The save enrolls the plate in all enabled cities and leaves the checked draft available for retry on failure. Signed-out saves and demo data stay local. Settings → Ticket monitoring manages individual enrollments. Use an Apple team and profile with Push Notifications enabled. Debug targets development and Release targets production. Match the backend APNs environment to the build. Local parking reminders work independently.

## What's built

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
- Tap any street on the map, or search every Syracuse street. Pan or zoom and the streets around
  the middle of the view are drawn from the data (up to 200 blocks at a time; none when zoomed out
  past the city).
- Everything lives in one panel that drags like the Apple Maps sheet: collapsed to just the block
  and its risk, a summary, or full height. Street search and a street's blocks open inside that
  same panel, sliding in beside the rail. Moving between pages never changes the panel's height:
  it stays where you left it until you drag it, tap More or start typing (tapping the search field
  takes it to full height). On a narrow screen, opening a street moves the map to show it.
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
- Reminders (local notifications, asked for the first time you park): before ticketing picks up,
  15 minutes before your time is up, and when it's up. They can be turned off on the page.
- SwiftData keeps each manually saved stay on this iPhone without automatic deletion. Extending
  updates the planned duration. Restarting creates a new stay. Only **I've Left** records a
  reported departure. An old pin is dismissed on launch or return a day after the timer ends.
  Locations distinguish GPS fixes from block midpoints. Existing timers migrate from
  `UserDefaults` with an unknown location source. Only newly saved stays enrolled in account storage can upload. CloudKit sync is off.
- Returning from Settings restarts permitted location updates and restores future reminders for
  a running stay when notifications are re-enabled. Returning alone never asks for permission.

### Vehicles

- Save cars and plates on the phone, with no account. Each shows as a license-plate card with
  its balance owed and total paid, and its tickets newest first. Total paid adds up the recorded
  charges of tickets marked Paid in full; Syracuse's site doesn't itemize partial payments.
- Add a plate by typing it or scanning it: the live camera (VisionKit) or a photo (Vision), read
  on the phone. A scanned plate needs the same text in two frames, and you confirm every
  character before checking it. The camera never guesses the state.
- A plate is looked up on the City of Syracuse's public ticket site before it's saved. A plate
  with no tickets needs a tick to confirm the text.
- Checks run when you open Vehicles (only for vehicles not checked for one hour), or when you
  tap Check Now. One check runs at a time, at most once a minute per vehicle, and tickets are
  merged by number and never deleted.
- Tap a ticket to see where it was written: CurbWatch matches the ticket's location text to the
  currently loaded Syracuse street data (`TicketLocator`) and draws the corner, block or street on the map. A pin
  appears only at a corner, and a place it can't match isn't mapped.
- **Privacy**. The local garage stores plates and tickets in Application Support
  (`Vehicles/vehicles.json`, protected until first unlock). Signed-in saves also store plates, states, NYC license types and monitored tickets in your account. The on-device portal client uses
  `https://mvb.syr.gov`, read-only: the tickets page for a session cookie, the ticket search and a
  ticket's detail (`TicketPortal`). Nothing ever goes to a payment page, there's no web view, and
  there are no analytics.

### Layout

- Everything lives in the panel. A Liquid Glass rail switches between Risk, Parked and Vehicles
  (the pages swap at once) and holds locate and search. On a narrow screen (iPhone, folded iPhone Duo) the
  panel floats along the bottom with the rail in its bottom-trailing corner and the content in a
  column beside it, the same width at every height; the rail fades away as the panel collapses,
  leaving the map clear. On a wide screen (unfolded iPhone Duo, landscape) the panel floats in the
  bottom-left corner and the rail floats on its own in the bottom-right corner.
- The rail lights up the chosen page's icon rather than circling it.
- The rail never moves: not while pages change, nor while the panel is dragged or settles. It
  lives in a layer of its own above the panel's sheet (`RailLayer`), because a sheet lays out its
  content at its new height in one step when it settles, which would make anything pinned to the
  panel's bottom jump.
- The panel is the same size on every page: the risk page sets its heights, and other pages lay
  out to them, with their last row level with the rail's foot.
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
| `CurbWatch/Model/Vehicles` | Saved vehicles (`VehicleStore`, `VehicleRecords`), the read-only ticket site client (`TicketPortal`, `PortalParser`), placing tickets on streets (`TicketLocator`), the scanner's plate filter (`PlateCandidates`) |
| `CurbWatch/Views` | The screen (`RiskHomeView`), the panel's state (`PanelModel`), its pages (`RiskPanel`, `StreetSearch`, `ParkedPage`) and rail (`PanelRail`), shared panel pieces (`PanelComponents`), dial, hourly chart, map |
| `CurbWatch/Views/Vehicles` | The Vehicles pages (list, vehicle, ticket, Add a Vehicle, scanner), the plate card and shared rows |
| `CurbWatchTests` | Swift Testing tests for the risk math, matching, parking reminders, the ticket site client (against a stub, never the network), saved vehicles, ticket placement and the plate filter |
| `Tools` | Data snapshot builder and the placeholder app icon renderer |

## How the panel works

The panel is a system sheet that never dismisses, so dragging, snapping and the hand-off between
dragging and scrolling are the system's own. On iOS 27 it uses `presentationPlacement(.leading)` and
a 390-point width, which the system ignores on narrow screens. Its three heights are measured from
the content: the header alone (collapsed), the header plus the summary, and the full screen.
`PanelDetents` explains how measured heights reach the sheet. Only the risk page reports heights, so
switching pages never resizes the panel. The map is never dimmed and never
moves when the panel is dragged or the keyboard appears: its insets depend only on the screen and
the panel's width.

Each map line is its own MapKit overlay. Past a few hundred of them MapKit's renderer keeps
evicting and rebuilding its buffers, and memory climbs into gigabytes, so `RiskModel.maxMapBlocks`
caps the map at the 200 blocks nearest the middle of the view.

## Notes for the Android port

The JSON snapshot is platform-neutral: Android can bundle the same file. The parts to port are
`RiskEngine.swift` (including `align`, which lines up dates when a stay crosses midnight) and
`BlockMatcher.swift`, plus `riskRise` and `ParkingReminders` in `Parking.swift` for the Parked
page. The tests in `CurbWatchTests` describe the expected behaviour. For the panel, Material 3's
`BottomSheetScaffold` with three anchored heights plays the same role as the sheet here, and a
`NavigationRail`-style column pinned to the screen's bottom-trailing corner, above the sheet,
plays the rail.

## Sentry monitoring

Use the **curbwatch-ios** client DSN only. Store it in an ignored `ios/.env.local`
as a single `SENTRY_IOS_DSN=...` line or inject the variable from a secret store.
Do not put a value in the shared Xcode scheme. An empty DSN disables reporting.

For a local simulator build run these commands from `ios/` on a Mac.

```sh
. ./.env.local
xcodebuild build -quiet -project CurbWatch.xcodeproj -scheme CurbWatch \
  -destination 'platform=iOS Simulator,name=iPhone Duo,OS=latest' \
  SENTRY_IOS_DSN="$SENTRY_IOS_DSN"
```

Xcode does not load dotenv files automatically. For a simulator app installed by Xcode,
launch it from the terminal with the variable above to override the bundled value.

```sh
SIMCTL_CHILD_SENTRY_IOS_DSN="$SENTRY_IOS_DSN" xcrun simctl launch --terminate-running-process booted com.curbwatch.app
```

Debug builds, simulators and normal Release builds report as **development**.
Only a physical-device Release build with the build setting
`SENTRY_ENVIRONMENT=production` reports as **production**. Xcode merges
`Monitoring.plist` into the app's generated Info.plist. A bundled client DSN can
be read from the app. Never bundle an auth token.

For a deployment, inject `SENTRY_IOS_DSN`, `SENTRY_AUTH_TOKEN` and
`SENTRY_ENVIRONMENT=production` into the release job, then run
`Tools/archive.sh "$PWD/build/CurbWatch.xcarchive"` from `ios/`. This archives the
app, uploads the dSYMs to **curbwatch-ios** and does not publish the app.
The SDK derives releases from the bundle identifier, version and build number.

Monitoring includes crashes, hangs, MetricKit diagnostics, API spans linked to Django,
response and transport counters, and server error logs. Trace and profiling-session
rates are each 100% in development and 10% in production. Replay samples all development
sessions, 1% of production sessions and buffers for errors in the rest. Text and images
are masked, with additional masks on maps, account, settings and vehicle screens.
Replay pauses during plate scanning. Touch recording and automatic network capture are disabled. Before distribution, verify
the masks on-device with synthetic data, especially during scanning and transitions,
and review privacy disclosures. Check the development project for a new trace and
use a test build detached from the debugger to verify crash reporting and symbols.
