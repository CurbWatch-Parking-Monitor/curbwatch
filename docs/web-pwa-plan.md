# CurbWatch web app plan

Build one installable Angular app in `web/`. A driver should be able to check a block, park, find their car, manage vehicles and receive alerts in a browser. Every core flow should also work without installation. Background notifications depend on the browser and device.

Keep the [iPhone app](../ios/README.md), its Keychain sessions, the [mobile API](../backend/API.md) and the public website working throughout rollout. Use the current SwiftUI app as the feature reference, including the NYC and DC work in this checkout. The subscription screens are previews. There is no checkout or paid feature gate to build.

## One CurbWatch interface across devices

Use the [iPhone app’s existing compact and wide layouts](../ios/CurbWatch/Views/RiskHomeView.swift) as the design reference. A driver moving from iPhone to laptop should recognize the map, find the same controls and follow the same steps. Give the extra screen space to the map. Omit the earlier desktop sidebar, horizontal tabs and permanent search field.

![The same Marshall St Risk summary at desktop, tablet and phone widths](web-pwa-ios-layout.png)

### What moves as the window changes

| Window | Layout and interaction |
| --- | --- |
| Desktop | Float a roughly 390 px wide panel over the lower left of the map. Anchor the five-button vertical rail at the lower right. Keep the profile button at the upper right. Add hover and keyboard focus labels to the existing controls. |
| Tablet | Use the same wide layout whenever the panel and map fit side by side. Switch to the phone layout in a narrow split view. Preserve the selected block, panel height, active timer, draft and scroll position through resizing and rotation. |
| Phone | Float the sheet above the bottom safe area. Put the rail inside its lower-right corner, reserving a column for it below the header. Fade it out when the sheet collapses. Respect the software keyboard without moving the map. |

Build one shared Angular panel and rail. Choose placement by usable window width, even on a narrow desktop. Keep the map interactive and undimmed behind the sheet. Support collapsed, summary and full heights, with a grab handle and keyboard-accessible expand and collapse actions. Keep the rail stationary while the sheet moves.

### What stays the same

| iPhone reference | Web acceptance criteria |
| --- | --- |
| [Map](../ios/CurbWatch/Views/RiskMapView.swift) | Preserve the green enamel block sign, blue location dot, color-coded streets, outlined selected segment with its dashed center at close zoom, and circular car and ticket pins. Keep Classic as the alternate map style. |
| [Navigation](../ios/CurbWatch/Views/PanelRail.swift) | Use the same vertical order of gauge, car, license plate, divider, locate and search. Tint the active icon blue and keep the parking and balance indicators. Open Settings from the round profile avatar. Keep search, street details, garage and tickets in the same panel. |
| [Risk](../ios/CurbWatch/Views/RiskPanel.swift) | Keep the street and cross streets, **Change**, 270° activity dial, historical count, segmented duration picker and **Today, hour by hour** row in that order. **More** reveals the chart, week view and block details. Support touch, pointer and keyboard chart inspection with a fixed-height readout. |
| [Parked](../ios/CurbWatch/Views/ParkedPage.swift) | Start parking from the car icon. Keep the illustrated [I Parked Here button](../ios/CurbWatch/Views/ParkButton.swift), countdown ring, **Find Car**, **Add 1 hr**, **Start Again** and **I’ve Left**. Show the floating timer when the panel is collapsed. Keep the native receipt, sign and meter illustrations in stay details. |
| [Vehicles](../ios/CurbWatch/Views/Vehicles/PlateCard.swift) and [Settings](../ios/CurbWatch/Views/SettingsView.swift) | Match the embossed plate artwork, ticket rows, balance hierarchy, grouped settings, local avatars and parking-pass previews. Carry the same type, spacing and button shapes through sign-in, recovery, scanning, loading and errors. |

### Shared visual details

Derive Angular theme variables from [PanelComponents](../ios/CurbWatch/Views/PanelComponents.swift), [RiskStyle](../ios/CurbWatch/Views/RiskStyle.swift) and the [app accent](../ios/CurbWatch/Resources/Assets.xcassets/AccentColor.colorset/Contents.json). Start with the native measurements and adjust for text scaling and browser rendering.

- Use solid rounded sheets in `#FAFAFA` or `#202022`, 20 px inner margins, a 12 px gap beside the 48 px rail and 46 px tall rail buttons. Reserve the translucent glass effect for floating controls. Provide an opaque fallback.
- Use the iOS accent blue `#2E6BFF` in light mode and `#6194FF` in dark mode. Preserve the green `#29C285`, amber `#FFA31A` and red `#FF4554` activity marks. Pair color with text and use contrast-adjusted label colors where needed.
- Use system type, rounded tabular numerals for percentages and timers, and matching icon silhouettes. Keep the dial and timer near 112 px. Reuse CurbWatch artwork and web-compatible icons. Use the existing landing demo as a secondary visual reference when it agrees with SwiftUI.
- Match page transitions, chart scrubbing and the parking animation. Respect reduced motion. Support browser Back, visible focus, screen readers, large type and non-gesture alternatives. Keep plates and exact coordinates out of URLs.

## Data and sign-in

**Hosting proposal.** Serve the PWA at `https://app.curbwatch.io/` and route its relative API requests to the existing Django service through the HTTPS proxy. This gives the PWA its own [browser storage origin](https://developer.mozilla.org/en-US/docs/Web/API/IndexedDB_API), separate from marketing scripts. Keep `curbwatch.io` and `api.curbwatch.io/api/v1/` in place. Serve only app assets and allowlisted API paths on the app host. Keep admin restricted. Use the same proxy arrangement locally with HTTPS.

**One account, separate logins.** Reuse the existing [session records](../backend/core/models.py), [credential checks](../backend/core/accounts.py) and [expiry checks](../backend/core/auth.py). Each web login gets a fresh opaque credential, stored as a digest on the server with the same 30-day lifetime. Add a session kind with existing rows defaulting to native. Keep browser and native credentials valid only on their intended transport.

| Client | Contract |
| --- | --- |
| iOS | Preserve existing routes, status codes, JSON token response, bearer header, APNs registration and logout. Existing installs and valid sessions require no changes. |
| Angular | Add a browser namespace under `/api/v1/web/` for authentication and private actions. Reuse the existing serializers, querysets and business logic. Return profile and expiry only. Issue a host-only `Secure`, `HttpOnly`, `SameSite=Lax` [session cookie](https://developer.mozilla.org/en-US/docs/Web/HTTP/Guides/Cookies). Keep credentials out of JavaScript storage. |
| Public data | Reuse the existing cities, nearby streets and activity APIs. Keep the same city capabilities, pagination, response limits and error handling. |

1. Bootstrap a separate readable CSRF cookie with [Django](https://docs.djangoproject.com/en/5.2/howto/csrf/). Configure [Angular HttpClient](https://angular.dev/best-practices/security) for `csrftoken` and `X-CSRFToken`. Enforce CSRF and origin checks on browser writes, including anonymous signup, login and recovery. Rotate the CSRF token at login. [DRF's default session checks](https://www.django-rest-framework.org/api-guide/authentication/#sessionauthentication) alone leave anonymous login uncovered.
2. Have the cookie authenticator return the same session object in `request.auth` as the native authenticator. Reject mismatched credentials. Preserve rate limits across both paths. Expand the [cache policy](../backend/core/cache_policy.py) to cover browser responses, including errors, with `private, no-store`.
3. Restore the profile on launch and foreground. Sign-out revokes only that browser session, clears its cookie and account views across tabs, and removes its ticket push registration. Password change or reset revokes all sessions. Verify the session before opening the app. An already verified tab can use local features during a network failure until the session expires. Show when sign-out still needs a connection.

**What follows the driver.** Account enrollments, monitored tickets, notifications and synced parking history are shared through Django. The local garage, local profile and photo, active timer, unsynced stays and preferences stay in the browser that created them. Signing in cannot recover records stored only on an iPhone. Make this clear on shared computers and provide a separate, confirmed way to clear local data.

## Delivery sequence

### 1. Establish the baseline and test difficult browser features

- Capture light and dark iPhone reference screenshots for Risk at all three heights, search, Parked before and during a stay, Vehicles, ticket details, sign-in and Settings. Include the wide iOS layout. Use matching fixtures, times, locations and permission states in the browser. Record acceptance cases using [Swift tests](../ios/CurbWatchTests) and [Django tests](../backend/core/tests). Use synthetic plates, accounts and tickets. Include the current NYC and DC changes.
- Test map performance, offline reload, camera scanning and closed-app push early on a real iPhone, iPad and Android phone. Review the scanner, location helpers and tests in the local `v0.4.0` tag for reusable code. Avoid bringing back its Vue shell, database, authentication or root service worker.
- Build the Angular shell with strict TypeScript, standalone components, feature routes, a typed API client and shared state for map selection and parking. Load the scanner only when opened. Add the manifest, install icons, standalone launch and a service worker. Use versioned caches and prompt for updates without interrupting an active stay. Limit [navigation fallback](https://angular.dev/ecosystem/service-workers/config) to app routes.

### 2. Ship an internal end-to-end parking flow

Start with **Log in or Sign up → Explore Syracuse → choose a block → Parked → I Parked Here → go offline → Find Car → I’ve Left**. Verify that an offline reload waits for a session check before restoring local records.

| Area | Acceptance criteria |
| --- | --- |
| Map | Use MapLibre GL JS with selectable block lines, activity levels, CurbWatch and Classic styles, search, recenter, manual selection and ambiguous GPS choices. A fix worse than 60 m never selects a block automatically. Provide a searchable list if map rendering fails. |
| Offline | Preload the shell and [Syracuse snapshot](../ios/CurbWatch/Resources/syracuse-risk.json) on first successful load. Render local street lines, labels and saved pins without a tile server. Verify attribution and permitted use for the online basemap before selecting a provider. |
| Activity | Match 1, 2, 4, 8 and 12-hour plans, the hour scrubber, Now, weekday grid, better start times, fine, violation and ticket facts. Include Syracuse's citywide patterns, busiest streets and categories when the whole snapshot is loaded. Show actual coverage and distinguish insufficient evidence from zero activity. |
| Parked | Save a GPS fix or block midpoint, display the countdown and activity outlook, find the pin, extend up to 24 hours, restart with a new ID and record departure only on **I’ve Left**. Dismiss the pin one day after expiry without deleting history. Recalculate remaining time from timestamps on resume. |

Use [BigInt for bit operations](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Operators/Bitwise_OR) on the 52-week masks. Match [Swift](../ios/CurbWatch/Model/RiskEngine.swift) and [Django](../backend/core/activity.py) for city time, the 15-minute overlap rule, crossing midnight, daylight saving transitions and counting a date once. Describe past block activity without predicting personal odds.

**Verified test case.** For the Syracuse snapshot ending December 9, 2026, the 100 block of Marshall St on Tuesday at 10 AM yields 7, 9, 20, 21 and 25 ticketed days out of 52 for the five durations. The four-hour result is **38% moderate**. A JavaScript number-based bitwise OR counted only 12 days, which would incorrectly show 23% low. Pin this example to that snapshot revision in tests.

### 3. Connect accounts, nearby streets and parking history

- Implement the sign-in contract above, account creation, eight-digit email recovery, password change, session expiry and return to the requested screen. Keep the public demo available without an account. Support disabled mail, validation errors and rate limits. Keep local name, email, avatar selection, photo crop and removal separate from login details. Include permission guidance, attribution, privacy, terms, version and the local Free, Plus and Family preview.
- Reuse [Nearby](../backend/core/nearby.py) for Bethesda, Buffalo, Syracuse, Washington, DC and New York City. With permission and Nearby enabled, send coordinates rounded to three decimals for a 1 km area. Refresh after 400 m or 15 minutes on a location update. Handle truncated results, weak fixes, unavailable location and no coverage. Preserve DC quadrants, NYC boroughs and Queens ranges. Let desktop users choose a city and map center manually when GPS is unavailable.
- Store local records in IndexedDB. Request persistent storage and handle [quota, eviction and private browsing](https://developer.mozilla.org/en-US/docs/Web/API/Storage_API/Storage_quotas_and_eviction_criteria). Save the city and stable block key when supplied. Keep the pin when its block leaves the loaded map. Never treat snapshot array indexes as stable IDs.
- Explain indefinite account retention next to the parking actions. Automatically sync new and restarted stays, keyed by owner and client UUID. Keep older local-only records on the device. Recheck identity before retries on reconnect or foreground. Enforce the expected owner on the server so a login change in another tab cannot redirect a queued upload. Send extensions and explicit departures in order, surface conflicts and prevent duplicate writes across tabs. Never infer an active timer solely from missing departure data.

### 4. Bring over Vehicles and ticket monitoring

| Workflow | Acceptance criteria |
| --- | --- |
| Account garage | Support named cars, quick plate entry, state edits, renaming, removal, duplicate checks, recent tickets, total paid and outstanding balance. Enroll when saving and refresh stale account history on open. Merge by ticket number and retain history through failures. |
| Scan a plate | Use [camera access](https://developer.mozilla.org/en-US/docs/Web/API/MediaDevices/getUserMedia) or a local photo with a self-hosted OCR worker. Match native candidate filtering, require two matching live frames and let the driver confirm every character and choose the state. Stop the camera on exit. Keep images on the device and manual entry available. |
| Syracuse | Map ticket locations to a corner, block or street. Pin only a known corner. Keep unmatched locations as text. Warn that matching uses plate alone. Keep the local garage accessible from NYC and DC. |
| Account monitoring | Respect each city's `ticket_checks` flag. Require explicit enrollment, show last success and failures, and confirm removal with its effect on related tickets and notifications. Removing a local car or signing out leaves monitoring active. Show paginated history and ticket events with read state. |
| DC and NYC | Keep official DMV, alert and Finance links free of identifiers. DC checks use plate and state. A missing ticket does not establish payment. NYC also needs registration type. Show release dates, per-vehicle history, unknown balances and status changes. Keep provider credentials on the server. |

**Syracuse history.** Use the account’s enrolled Syracuse vehicle ID for every history page. Display a pending state until a scheduled check succeeds. Keep plates and results out of logs and service worker caches.

### 5. Deliver reminders and ticket alerts

- Implement the native parking schedule for rising activity, 15 minutes remaining and expiry. Offer foreground reminders offline. For closed-app reminders, offer separate opt-in Web Push using short-lived schedules with only an opaque identifier, delivery times, event types and subscription details. Require a session. Saving a stay does not enable push notifications. Replace or cancel schedules on extension, restart, departure and opt-out. Warn if an offline change cannot reach the server yet.
- For account alerts, add [Web Push subscriptions](https://developer.mozilla.org/en-US/docs/Web/API/PushSubscription) tied to browser sessions alongside existing APNs, FCM and email delivery. Use the existing Celery delivery process, validate push destinations, keep signing keys server-side and remove expired subscriptions. Deduplicate events and omit plates, locations and balances from notifications. Require a valid session to open private details.
- Show the actual capability and permission state. On [iOS and iPadOS](https://webkit.org/blog/13878/web-push-for-web-apps-on-ios-and-ipados/), guide drivers through Home Screen installation and a user-initiated permission request. [Browsers can stop background workers](https://developer.mozilla.org/en-US/docs/Web/Progressive_web_apps/Guides/Offline_and_background_operation). Closed-app, offline delivery at an exact time cannot be guaranteed. Keep the countdown, ticket inbox and optional ticket email usable independently.

### 6. Verify and release

1. **Compatibility.** Run the existing isolated Django suite and OpenAPI validation, the iOS simulator suite and unsigned release build, plus Angular type, unit and browser tests. Test simultaneous native and browser sessions, independent logout, global password revocation, expired credentials, rejected CSRF requests, cross-account isolation and unchanged native push delivery.
2. **Browser coverage.** Exercise Chromium, Firefox and WebKit at phone, tablet, split-screen and desktop widths. Verify actual install, camera, location, denied permissions and push on iPhone, iPad and Android. Include keyboard-only use, screen readers, 200% zoom, reduced motion, offline restart, multiple tabs and updates during an active stay.
3. **Privacy and resilience.** Allowlist static assets and public offline data in the service worker. Bypass all API requests, especially login, coordinates, vehicle history and account data. Inspect caches, browser storage, logs and telemetry with synthetic data. Verify logout, storage failure, slow networks, city changes and failed providers. Keep mock providers in automated tests.
4. **Rollout.** Add a reproducible web build, Compose and proxy configuration, CI checks, API documentation, privacy updates and operator instructions. Deploy additive backend changes first. Enable the PWA for internal testing, then a limited beta. Link it from the landing page after the checks pass. Keep the previous web build available and ship a worker rollback path. Turning off web features must leave native sessions, data and delivery intact.

**Visual review before release.** Compare matching iOS and browser screenshots side by side at phone, tablet and desktop widths in both themes. Check control positions, labels, street highlights, dial proportions, spacing, typography, plate artwork and transitions. Verify the rail stays still and the map stays centered during a sheet drag. Add browser screenshot tests for these states with fixed data and time. Record platform differences such as map labels, fonts and blur.

**Release criterion.** A driver can complete every workflow above on each layout, with permission and connectivity limits explained at the point of use. Publish after the visual review, vehicle, notification and compatibility checks pass.

<details>
<summary>Layout study and original prompt</summary>

The built-in Image Gen tool produced [this layout study](web-pwa-ios-layout.png) from the SwiftUI design details. It illustrates placement and proportions. The three mockups share an illustrative map. Use actual city geometry and the native colors and measurements above for implementation. The SwiftUI screens take precedence wherever the illustration differs.

```text
Create a NEW crisp retina landscape UI design study with THREE fully visible screenshots side-by-side of exactly the same native-style CurbWatch Risk screen adapted from SwiftUI to an Angular PWA. Show one wide desktop (49% of width), one portrait tablet (29%), one narrow phone (22%). Clean thin pale gray gutters only. No captions, devices, perspective, shadows around screens, system status bar or browser frame. Make the overall image wide; keep each UI fully readable. This comparison proves to an iPhone user they are using the SAME app across three devices. Light mode, realistic native system typography, clean and precise.

All three views: The entire window is one undimmed, finely drawn flat street map, right to the edges and behind the floating UI. Pale cream-grey footprints, white roads, muted green parks, restrained small cartographic labels. University district, Syracuse NY. Several colored curb segments with rounded ends in jade green, amber and a few coral, not a route. The same selected horizontal block has a white halo, thin charcoal outline, bright amber fill and dashed white center stripe. Centered on it a blue GPS dot halo, just above the dot a small physical dark green street blade outlined in white with two silver screws and exact white 'Marshall St  100'. Put this in the open region of the map where never obstructed. ONE small white frosted round button with a blue person silhouette in the top RIGHT corner of EACH map.

Critical: The same iOS floating solid off-white #FAFAFA rounded rectangular summary sheet at bottom LEFT over the map in BOTH desktop and tablet. Clear gap inset from left and bottom window edges, soft contact shadow, smooth continuous 30px corners and tiny centered gray grab handle. It takes about 46% of desktop width, 72% of tablet width; generous open map above and to right. NEVER a sidebar. Phone has the identical sheet spanning the bottom with 8px gap all round, about half screen height. No dimming. No top bar, logo, wordmark, tabs, search box, footer, card grid, chart, or extra CTA. This is the default summary only.

Inside EACH sheet copy the following compact iPhone layout EXACTLY in the same order, no other text:
1. Small blue location arrow and blue 'YOU’RE ON' above bold black 'Marshall St' and gray '100 block · Crouse to University', pale blue capsule 'Change' at right of the header.
2. After generous gap a 270 degree gray track gauge open at bottom, the first 38% of track from bottom left filled from green to amber, bold black '38%' and tiny muted 'ACTIVITY' centered inside. To right bold warm amber 'Moderate activity' and smaller graphite 'Ticketed on 20 of the last 52 Tuesdays, 10 AM – 2 PM.' with the count in semibold.
3. Smaller muted 'Parking for' above an iOS light gray segmented control '1 hr    2 hr    4 hr    8 hr    12 hr' selected 4 hr on raised white segment.
4. Last small bold gray 'Today, hour by hour' with 'More' and upward chevron aligned right.
No dividers between rows. Use near black for main text and crisp system sans, harmonious white space with generous internal padding.

Essential navigation: Every single view has ONE SLIM VERTICAL frosted white glass capsule with FIVE distinct simple icons stacked vertically. From top to bottom: blue selected speedometer gauge icon, black outline front view car, black outline license plate, a little thin separator line, a diagonal blue location arrow, a black magnifying glass. No text labels, no circles behind individual icons. On desktop and tablet this rail floats separately at the far bottom RIGHT corner of the MAP, away from the sheet. On the PHONE ONLY this five-button vertical rail is inset INSIDE the bottom right edge of the sheet alongside the content below the header; keep the text column left of it. Include all controls; fit every screen. Practical native HTML, SVG and CSS components. No inventing other interface elements.
```

</details>
