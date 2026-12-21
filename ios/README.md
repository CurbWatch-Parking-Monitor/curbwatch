# CurbWatch for iPhone

Native SwiftUI app (iOS 26+, Liquid Glass). The [mobile API](../backend/API.md) lives at https://api.curbwatch.io/api/v1/.

## Open and run

1. Open `ios/CurbWatch.xcodeproj` in Xcode 27.
2. Pick an iPhone 18 Pro or iPhone Duo simulator and press Run.
3. Sign in, then simulate a location in Syracuse (Features ▸ Location ▸ Custom,
   `43.04162, -76.13550` is the 100 block of Marshall St).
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
Stable releases with iOS changes run simulator tests before signing.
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

Signed-in product observations use [Analytics.swift](CurbWatch/App/Analytics.swift) and the [client event contract](../docs/analytics/events-v1.schema.json). The account is verified before the queue is bound. Local-only stays have no parking events. Only the occurrence minute and closed categories or bounded measurements are sent. Sign-out clears pending observations. The [privacy notice](../landing/privacy/index.html) describes this separately from Sentry. Review the product interaction, performance, coarse city and account linkage disclosures with each App Store release.

## TestFlight releases

For a published stable `vX.Y.Z` release on main, Linux checks for changes since the last
successful TestFlight upload. Only changes to iOS build inputs trigger simulator tests
and a signed upload for internal testers. Public submission and release are manual.
See [TestFlight setup and release steps](TESTFLIGHT.md).

## Account and map integration

The signed-in app loads vehicles, tickets, settings, profile and current parking from the database. The Keychain holds the session credential, expiry and account ID. Sign-out clears in-memory account data.

Parking changes require database confirmation. A failed request can retry with the original stay ID on account reload or foregrounding the app. Pending changes stay in memory for that sign-in and clear on app termination or sign-out. The app shows only the confirmed pin. Check the account after any interrupted save.

Creating an account in the app opens a welcome screen before the map. Returning drivers go straight to the map. Earlier device records may have been shared across accounts. The app leaves those files untouched and never reads or uploads them. Only debug demos and tests can open explicit vehicle fixture files.

Nearby mode sends coordinates rounded to three decimal places for a 1 km map. The client requests another subset after moving 400 m or on a location update after 15 minutes. With Nearby off, GPS matching uses streets already available on this iPhone, including downloaded cities. The default view starts in Syracuse. Street search uses the signed-in map catalog. Address queries of at least three characters also go to Apple Maps with an optional regional hint. Selecting an address shows a pin and only reports activity for a matching street within 60 m. Moving to an uncached area requests authenticated map files by content hash. These requests can disclose the area being viewed to CurbWatch. Tapping a block outside the GPS area keeps the saved parking session and vehicle city separate. Locate returns to GPS.

To test offline use, choose **Settings → Offline maps → Download all maps** and wait for all cities to finish. Stay signed in, switch to airplane mode, relaunch and check a street in another city. Confirm the street lines, block details and available activity still load. Apple Maps backgrounds and address search may require connectivity. Reconnect to check updates. Sign out to clear saved data.

### Denver, Colorado

With Nearby streets active, simulate downtown Denver (39.740, −104.990). Verify area or night sweeping guidance and citywide ticket counts. No hourly estimate should appear. Check that saved stays use Mountain time.

### Boulder and Colorado Springs

Simulate Boulder (40.017, −105.279) and Colorado Springs (38.834, −104.823) with Nearby streets. Expect mapped blocks, Mountain time stays and no activity estimates.

### Buffalo

Search or browse Buffalo streets, or use Nearby for current municipal street activity. When monitoring is available, a garage save enrolls the plate and state with BuffaloNYBillPay. Use Ticket monitoring to review enrollments and reported balances. The first successful check establishes a baseline. A missing ticket does not establish payment.

### New York City

With Nearby streets on, simulate Manhattan (40.754, -73.986), Brooklyn (40.687, -73.978), the Bronx (40.861, -73.891), Queens (40.749, -73.883) and Staten Island (40.641, -74.077). Check street labels, Queens address ranges, reporting dates, planned activity and saved spots. Switch to DC and back to offline Syracuse and verify that the correct Vehicles page opens.

Vehicles displays account history for NYC registrations. Settings → Ticket monitoring also opens that history regardless of location. To [enroll an NYC vehicle](../backend/README.md#new-york-city), select a registration state and license type and confirm authorization. Check multiple vehicles, unknown balances, failed checks and removal with test data. NYC publishes new tickets weekly.

### Montgomery County, Maryland

The Bethesda map shows weekday totals for matched streets. The county archive lacks reliable hour information. Settings → Ticket monitoring accepts a plate and registration state and opens paginated county history. The initial successful check establishes a baseline. Tickets may take up to seven days to appear.

### Washington, DC

With the [default backend](../backend/README.md#washington-dc), sign in, enable **Nearby streets** and simulate `38.898, -77.026`. Check the quadrant, coverage dates, cross-city search, planned activity and a saved stay. Move to Syracuse and back. An out-of-area stay should keep its pin and regain its activity when the same block returns. Switching Nearby off keeps cross-city search available.

In DC, **Vehicles** includes Add and monitored ticket history. Signed-in users can enter a plate and registration state there and authorize hourly checks. The server solves the image CAPTCHA through CapSolver; no API key ships in the app. The portal lists tickets currently due, and disappearing tickets are not automatically marked paid. Saved Syracuse tickets are available explicitly through **View Syracuse vehicles**. Changing cities leaves account enrollments intact.

Signed-in drivers use **Save and Monitor** with or without a vehicle name. The registration state defaults to NY and License Type to PAS (passenger). Monitoring notifications default to on. Change them on the vehicle or in Settings → Ticket monitoring. Muting alerts keeps ticket history up to date. The save enrolls the plate in all eligible garage cities and leaves the draft available for retry on failure. Demo data stays local. Settings → Ticket monitoring manages each registration across all supported locations. Use an Apple team and profile with Push Notifications enabled. Debug targets development and Release targets production. Match the backend APNs environment to the build. Local parking reminders work independently.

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
- New accounts request a six-digit email code via `signup/code/`. The code field supports
  AutoFill and paste, including leading zeroes. Edit details to fix an address or resend
  after one minute. The code is valid for 15 minutes. Deploy the matching API and mail
  worker before distributing this build.
- The app uses `signup/`, `login/`, `me/` and `logout/` under
  `https://api.curbwatch.io/api/v1/auth/`. It stores the returned session and its expiry
  in this device's Keychain. The foreground path checks the session before loading
  account data. The first read retries brief network and server failures twice.
  Sign-out cancels the read. Expired and revoked sessions return to sign-in.
  Opening the account requires a connection. Sign out from the Account section of Settings.
- `AccountTests` uses simulated responses and an isolated test Keychain item. It does
  not create accounts on the production service.

### First-run tour

After successful email verification and account creation, the first session opens
**Welcome to CurbWatch**. Choose **Start the tour** or **Skip tour**.
Signing in to an existing account or restoring a session goes straight to the map.
This includes new devices, older accounts without saved tips and interrupted tours.
Page tips appear only after the driver starts the tour or requests a replay.

To practice, tap Search, then Broadway in Manhattan. The tour uses
the ordinary street lookup and highlights the block with the most tickets
among blocks with address ranges and hourly history. The row shows the
count over the full reporting period. Select it to see the share of comparable
days with tickets during the current time window. Tap **Next** on **Read the risk dial**
to expand the menu to full height without changing your stay length.

The tip names a peak hour and the chart outlines its bar. Slide to the marked
hour and lift your finger or tap the bar. If you miss, the tip tells you which
way to slide. Tied peaks count and any hour works if all hours have equal
activity. Tap **Next** to see the block’s ticket count for the past year,
typical fine and most common violation. **Not listed** means the data has
no fine amount. Tap **Done** to finish. Practice works outside a coverage area
and leaves parking sessions alone. Regular searches keep their usual order.

Only the requested control and the tip card respond while a lesson is visible.
The map, unrelated tabs, sheet drags and back swipes stay inactive. The dial
step accepts only **Next** or **X**. The chart step lets you interact directly
with the hourly ruler. Reduce Transparency substitutes dimming for blur
and Reduce Motion uses a short fade. The X dismisses a tip. Parking, Discover and
Vehicles get their own tips when first opened. **Next** on **Remember your spot**
and **Done** on **Add a vehicle** and **Pick a report** close the tip and leave
the current page open. The Broadway stops share the existing search preference.
The ticket history lesson shares the hourly preference.

The account stores seen tip names in `tourTips`. The server merges these on
write, even if multiple devices save out of order. No local preference is needed.
**Skip tour** and the first tip’s **X** mark the set as seen. **Settings → Take the CurbWatch tour**
replays the tips for the current session without changing the saved set.

### Risk

- Finds the block you're on from GPS (same matching rules as the web app: 75 m reach, fixes worse
  than 60 m never pick a block on their own).
- When it can't tell which block you're on (intersections, weak GPS), it lists the closest blocks
  with their risk and lets you pick.
- If a reliable fix has no nearby blocks, **Explore parking** offers two example
  streets from the closest indexed areas. Search also lists examples when there
  are no nearby results. The app opens a street only after a tap. Back returns to
  the page that opened it. A missing match never produces a ticket estimate.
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
- Pan or zoom in a covered city to see mapped streets and any available activity. Tap a street to check a block. Gray streets lack sufficient history.
  The map draws one city at a time. When cities overlap, it prefers coverage under the
  center of the exposed map and then the nearest city center. Outside coverage only the base map appears.
  Downtown Bethesda and the Colorado maps use solid gray lines because they lack hourly data.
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

- Discover keeps two city reports, **Leaderboards** and **Data for nerds**.
  Each remembers its own city filter. Tap a podium step or ticket to open
  the street on the map, then swipe back to the report you came from.
- Expand Discover to see a **Weekly spotlight** below Friends and Wrapped.
  It uses the latest published week for the current GPS area. Browsing a
  different city leaves it in place. It stays hidden without a location
  match or a local weekly report. The spotlight shows the city and dates.
  Tap it for that week’s breakdown,
  then swipe back to Discover. If only rankings are available for that
  week, the spotlight opens the city’s most ticketed streets instead.
- **Leaderboards** compares the three most or least ticketed streets. The
  **Weekly snapshot** below the podium lists the ranked streets, their
  locations and ticket counts. When cities publish different weeks, each
  ticket shows its own dates. Equal ranks share a medal and podium height.
  For ties across cities, the combined list takes one street per city
  before taking a second from the same city. A zero is a count for a
  previously active street. These totals cannot measure how many people
  parked or whether a spot is legal.
- **Data for nerds** presents up to three illustrated jokes on a dotted
  background that follows the phone’s appearance. All cities draws from
  the available cities independently of the podium. Choose a city to narrow
  the list and see a street label above each joke. When cities report different
  weeks, each card shows its own dates. A shared week appears once above the list.
  Tap a joke for the reporting dates, citywide weekly total, daily average
  and share recorded on the mapped street
  with the most tickets in that category. If that street also appears in
  the city’s weekly rankings, the detail includes its total across all
  violations. **See blocks on the map** opens the block map. Swipe back once for
  the same breakdown and again for the filtered list.
- Both pages start with the bundled weeks and refresh through the signed-in feed at
  `GET /api/v1/streets/leaderboards/`. Each city’s rankings and violation
  breakdowns update independently. A newer ranking can arrive while the
  breakdown still shows an earlier week. Its dates, counts and street
  totals stay together. Each city picker lists only the cities with data
  for its report. A note identifies saved weeks when the feed is incomplete.
  Successful results stay in memory across tabs for five minutes. Refresh
  bypasses that timer. Network failures and empty imports leave the last
  available reports on screen.
- The snapshot in `CurbWatch/Resources/weekly-streets.json` contains public counts,
  by street and category, dates and ties. It covers the seven days ending on each city's stated date. The initial export uses the municipal issuance feeds for
  [New York City](https://data.cityofnewyork.us/resource/pvqr-7yc4.json) (September 30, 2026),
  [Washington, DC](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Violations_Parking_2026/MapServer/9)
  (October 31, 2026) and
  [Syracuse](https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/Parking_Violations_2023_Present/FeatureServer/0)
  (December 9, 2026). Match addresses using the backend street keys, keep boroughs
  and quadrants, restrict NYC to supported parking codes across fiscal files,
  and count ties across all eligible mapped streets. Hourly map masks record
  presence only and cannot supply ticket totals. The block cards show the map's
  longer 52-week period. NYC's no-parking count uses code 20, double parking
  uses 46 and street cleaning uses 21.
- For future updates, publish the [weekly street totals](../backend/README.md#city-ticket-leaderboards)
  and export only aggregate counts from the signed-in feed for cities with weekly reports. Check
  dates and run `StreetLeaderboardTests` before shipping. No network request
  is needed to build the app.

### Friends, Parking Buddy and Wrapped

- The two compact buttons below the city reports open Friends and Wrapped.
  They use a native navigation sheet and return to the same map and panel height.
  The account API and sharing rules are described in [Friends](../backend/FRIENDS.md).
- Choose a handle, then send a request by exact handle or preview an invitation
  link. The QR code is generated on the phone. Scan it in Add friends or
  paste the link. Links are single-use and expire after 24 hours.
- Choose monitored registrations in **Vehicles for stats**. Exclude incorrect
  ticket matches there. New registrations stay outside this selection.
  Friendships start with no sharing. Open a friend to preview and confirm
  which stats, boards and earlier records they can see.
- **Friend rankings** uses server scores and ranks. **Challenges & groups**
  supports 30-day races and ticket-free months. Review the participants
  and join explicitly, even as organizer. **Activity** includes reactions,
  reports and muting. Private information stays out of the street podiums.
- **Parking Buddy** is also available below a saved timer. A friend can
  accept one deadline and schedule a local reminder. Changing the deadline
  requires a new invitation. The app checks pending reminders when active.
  Offline devices can still show a reminder after a change.
- **Wrapped** shows the server's receipt for the selected year. Group receipts
  open from a group and need each member's approval before export. The exported
  bytes must match the preview. See [Wrapped](../backend/FRIEND_WRAPPED.md).
- These screens use the current account and keep responses in memory only.
  Social actions are never queued for offline replay. CommunityTests uses
  synthetic data and makes no live requests.

### Vehicles

- **Ticket inbox** is available across city views. Open an alert for the
  current ticket details or swipe to mark it as read. It is separate from
  friend activity, and the backend owns the read state.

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

## How the activity number works

The [server](../backend/core/atlas.py) publishes a block’s ticketed-day count and activity level for each supported time window. The percentage on the dial is the count divided by the number of comparable dates. A date counts once even when several tickets were issued. The percentage describes ticket history, not a driver’s personal odds. The map and the dial use the server’s activity level, so a peak hour can be marked high even if its percentage is small.

The phone selects the window in city time. A planned stay includes hours with at least 15 minutes of overlap. Streets with insufficient history or only city-wide records do not get invented hourly estimates.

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

## Street data and updates

The app loads the authenticated catalog and verifies the length and SHA-256 of each downloaded file. `StreetIndex` reads the files needed by the viewport, street, or parking spot. `StreetRenderer` draws the MapKit overlay using those records. The simulator test target alone builds sample catalogs with `Tools/map_fixtures.py` and the city seeds.

Offline downloads are encrypted per session. A complete city replaces its previous revision only after verification. Unchanged files are reused during refresh. Automatic checks run on reconnect and when due on launch, foregrounding or an iOS background refresh. Low Power Mode and Low Data Mode defer automatic work. Cellular data may be used. **Free up map storage** removes the downloads and stops scheduled map updates.

## Notes for the Android port

Use the authenticated catalog and map file endpoints. The parts to port are
`RiskEngine.swift` (including the packed window lookup) and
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
