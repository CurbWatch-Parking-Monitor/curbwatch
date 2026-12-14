# CurbWatch for iPhone

Native SwiftUI app (iOS 26+, Liquid Glass). The sign-in screen uses the CurbWatch mobile API.

## Open and run

1. Open `ios/CurbWatch.xcodeproj` in Xcode 27.
2. Pick an iPhone 18 Pro or iPhone Duo simulator and press Run.
3. To test outside Syracuse, set a simulated location in Syracuse (Features ▸ Location ▸ Custom:
   `43.04162, -76.13550` is the 100 block of Marshall St), or tap **Explore Syracuse** in the app.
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

## What's built

### Accounts

- The first launch requires a CurbWatch account. Create one with first name, last name,
  email and password, or sign in with email and password. There is no guest mode.
- Sign-in and registration require separate checks for the Privacy Policy and Terms
  and Conditions. The reader uses bundled copies so both work offline. Acceptance
  dates and document versions are stored only with the current session in Keychain.
  Signing out removes them. Parking uploads and vehicle monitoring remain separate.
- To update the copies from the website source, run `python3 Tools/import_legal.py origin/main`
  in `ios` after fetching the published release. Review the generated JSON and update
  the expected versions in `AccountTests`. Current source revision is `b9c0c93`.
- **Forgot password?** uses `password-reset/` and `password-reset/confirm/` under the same
  auth URL. Email delivery must be enabled on the server. The eight-digit code expires
  in 15 minutes. After a reset all sessions end and the user signs in again.
- **Settings → Account → Delete account** requires the current password and an
  explicit confirmation. Deploy `POST /api/v1/auth/delete-account/` before releasing
  the client. Only HTTP 204 confirms deletion. A rejected password or unavailable
  endpoint leaves the session intact. HTTP 401 returns to sign-in without reporting
  a successful deletion. Shared on-device records remain independent of the account.
- The app uses `signup/`, `login/`, `me/` and `logout/` under
  `https://api.curbwatch.io/api/v1/auth/`. It stores the returned session and its expiry
  in this device's Keychain. An unexpired session keeps working offline. A revoked or
  expired session returns to sign-in. Sign out from the Account section of Settings.
- The editable profile, vehicle list, tickets and parking timer still belong to the device.
  Signing out leaves them available to the next account on the same phone.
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
- Tap any street on the map, or search every Syracuse street. Pan or zoom and the streets around
  the middle of the view are drawn from the data (up to 200 blocks at a time; none when zoomed out
  past the city).
- Everything lives in one panel with collapsed, summary and full heights. When collapsed,
  the block stays in the header and its risk dial appears in the map's top-left corner.
  Street search and a street's blocks open inside that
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
- Tap Reminders to turn parking notifications off or choose a warning 5, 10, 15, 20 or 30
  minutes before your stay ends. The default is 15 minutes. Changes apply to the current
  stay and future stays. When enabled, you also get alerts before ticket activity picks up
  and when time runs out.
- SwiftData keeps each manually saved stay on this iPhone without automatic deletion. Extending
  updates the planned duration. Restarting creates a new stay. Only **I've Left** records a
  reported departure. An old pin is dismissed on launch or return a day after the timer ends.
  Locations distinguish GPS fixes from block midpoints. Existing timers migrate from
  `UserDefaults` with an unknown location source. There is no server upload or CloudKit sync.
- Returning from Settings restarts permitted location updates and restores future reminders for
  a running stay when notifications are re-enabled. Returning alone never asks for permission.

### Vehicles

- Save vehicles on the phone. Each shows as a license-plate card with
  its balance owed and total paid, and its tickets newest first. Total paid adds up the recorded
  charges of tickets marked Paid in full; Syracuse's site doesn't itemize partial payments.
- **Add** opens the full-height form. The name is optional. An unnamed vehicle appears under its
  plate number. Saving returns to the vehicle list with the updated totals.
- Add a plate by typing it or scanning it: the live camera (VisionKit) or a photo (Vision), read
  on the phone. A scanned plate needs the same text in two frames, and you confirm every
  character before checking it. The camera never guesses the state.
- A plate is looked up on the City of Syracuse's public ticket site before it's saved. A plate
  with no tickets needs a tick to confirm the text.
- Turn on **Settings → Notifications → Ticket alerts** to watch all saved plates. Allow
  notifications when prompted. **Send test alert** previews a banner without adding a ticket. This switch is independent of parking reminders. Tickets already
  present when a plate is saved form the baseline. Each newly found ticket or change of status
  gets a local notification. Tap it to open the ticket. A balance edit alone stays silent.
- Opening Vehicles checks plates last checked at least 30 minutes ago. With alerts on, CurbWatch
  also checks while active, on return, and during iOS Background App Refresh. iOS chooses when
  background checks run. A change is reported when observed, so a status that starts and ends
  between checks can be missed. Check Now requests an earlier check (once per minute per plate).
- All checks share the same queue. Tickets are merged by number and never deleted by a check.
  Pending alerts are stored with the vehicle archive until iOS accepts them. Turning alerts off
  clears unsent alerts. Removing a vehicle removes its pending alerts.
- Tap a ticket to see where it was written: CurbWatch matches the ticket's location text to the
  bundled street data (`TicketLocator`) and draws the corner, block or street on the map. A pin
  appears only at a corner, and a place it can't match isn't mapped.
- **Privacy:** plates and tickets stay on the phone, in one file in Application Support
  (`Vehicles/vehicles.json`, protected until first unlock, not synced). The only requests go to
  `https://mvb.syr.gov`, read-only: the tickets page for a session cookie, the ticket search and a
  ticket's detail (`TicketPortal`). Nothing ever goes to a payment page, there's no web view, and
  there are no analytics.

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

It is the same measure as `backend/activity.py` (share of comparable dates with a ticket), but per
block instead of per street, and exact for multi-hour stays. Levels use the backend's cutoffs:
low under 25%, moderate under 60%, high from 60%.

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

For the splash, `CurbWatchMark.swift` holds the SVG path data and the circle the light follows
(centre 512, 512, radius 325 in the icon's 1024-unit space; the wheel at 53.1°, the W's tips at
218.7° and 321.1°, clockwise from three o'clock). `SplashTimeline` lists every beat in seconds,
and a Compose `Canvas` with `Path.addPath`, `PathMeasure` for the trimmed reveal strokes and a
`sweepGradient` for the cooling ink can redraw it frame for frame.
