# CurbWatch for the web

The Angular PWA uses the iPhone icon, risk data and adaptive panel layout. Log in or sign up to open the map. The landing page links to `/#login` and `/#signup` on the app origin. A valid session skips these forms. Direct links such as `/#vehicles` or `/#settings/inbox` open their destination after authentication. Click a street or use search to check a block. Use the car button to save a stay. Tap the grab handle for details, drag to change panel height, or focus the handle and press ↑ or ↓. Escape steps back. The five map controls move inside the sheet below 730 CSS pixels.

In **Today, hour by hour** or **Your stay, hour by hour**, tap a bar to inspect an hour or drag across bars to select a range. You can also hold Shift and click another hour or use Shift with the arrow keys. Each date with a ticket during the selected hours counts once. **Now** returns to the current hour. Exploring history leaves your parking duration and timer unchanged.

## Run locally

From the repository root, with Docker Compose and the [backend configuration](../backend/README.md) in place, run the following. On a new checkout, create the ignored environment file first with `python3 backend/bootstrap.py`.

```sh
docker compose up -d --build --wait
```

Open [localhost:8088](http://localhost:8088/). This starts the usual backend and workers as well as the web app. Set `WEB_PORT` to change its loopback port. For a local preview without scheduled jobs, start only the web service and its dependencies with `docker compose up -d --build --wait web`. Use disposable test data. The default API and landing page are still available on 8086.

For hot reload, run the backend and use Node 24 or 26 in this directory.

```sh
npm ci
npm start
```

Open [localhost:4200](http://localhost:4200/). The Angular development server proxies requests to 8086 and skips service worker registration. Use the production build to test offline support. Do not expose the development server.

## Data and device behavior

- Pan or zoom to see activity across the visible street grid. Click a street in the city overview to open its block details, or select a city to visit its center. **Show all** fits all supported cities on the [regional map](../THIRD_PARTY_NOTICES.md). At that scale the street grid and activity colors are hidden.
- The app keeps the selected block while loading the visible area. It sends [the web API](../backend/API.md#browser-sessions) padded map bounds rounded outward to three decimal places. The city overview requests street lines grouped by activity for the selected hours. Small pans reuse a canvas with a 96 px margin. Longer overlapping pans request exposed strips, with a full refresh after three extensions or when the selected hours change. Dense city views use one backing pixel per CSS pixel. Street-level views retain high-DPI detail within a five-megapixel canvas budget. Street level loads full block details. [MapLibre](src/basemap.ts) draws OpenStreetMap vector tiles beneath the transparent parking canvas. CurbWatch supplies the activity colors, selectable blocks, ticket highlights and parking pins. Background roads do not imply ticket coverage.
- Online, the browser requests tiles and fonts from [OpenFreeMap](https://openfreemap.org/quick_start/). These requests reveal the viewed area and the browser’s IP address. They carry no CurbWatch cookies or referrer. No provider account or key is required. The service worker caches the bundled map assets and leaves external requests to the browser. If tiles fail, WebGL is unavailable or the browser goes offline, the map draws the bundled geography and available blocks. Tile failures retry after 30 seconds. Reconnecting also reloads the basemap.
- Each launch or reload requires a connection to verify the browser session. In Settings → Offline maps choose **Download all maps** to save every supported city. Encrypted map data is bound to the signed-in session. While the app is open, updates run when connected and unchanged files are reused. Browser storage limits apply. Third-party basemap tiles require a connection.
- The initial selection is the 100 block of Marshall St in Syracuse. Use the locate control to share a fix with the app. Use Settings → Nearby streets for location-based server queries. Search always includes Syracuse. It also offers Bethesda, Boulder, Buffalo, Colorado Springs, Denver, Washington, DC and New York City when the server lists their snapshots. A remote area needs a connection. The offline map draws streets from the same snapshots and includes additional [OpenStreetMap](../THIRD_PARTY_NOTICES.md) context around University Hill. The bundled Bethesda map draws [county streets](../THIRD_PARTY_NOTICES.md) around the downtown parking blocks at both city and street zoom. These background roads help with orientation. Only blocks in the parking dataset are searchable and selectable. To refresh the bundled roads from the repository root, run `python3 web/scripts/bethesda.py` before rebuilding the web app.
- PostgreSQL stores the garage, parking history and current timer, profile, photo and preferences. The app restores these on sign-in and foreground. Private saves require connectivity. In Settings, review earlier browser data and choose **Import and monitor**. Only the signed-in account’s previous database is read. Import removes a record from browser storage after a successful server response.
- Choose **Denver, CO** for area sweeping guidance and **Citywide tickets** for annual totals by violation. Check the posted signs for your side of the street. **Vehicles → Colorado parking tickets** opens official sites without passing your plate or VIN.
- Choose **Boulder, CO** or **Colorado Springs, CO** for street maps, parking stays and timers. **Look up parking tickets** opens the local forms first. Copy a saved plate for Boulder’s street or garage lookup. For Colorado Springs, **Check with nCourt** sends a saved plate once with your confirmation. Review possible matches directly with the court. These cities have no block ticket history or recurring checks.
- [Server ticket checks](../backend/README.md#private-ticket-checks) start when a driver confirms a vehicle. Garage enrollment covers supported cities, including Montgomery County for eligible states. Monitoring notifications start on and can be changed on the vehicle. Refresh reads paginated account history. The initial scheduled check establishes the baseline. Open Settings → API & MCP to manage developer access. The scanner loads its worker and English model from this origin on demand. Camera access requires permission. A close-up photo or typed plate is also supported.
- Enabling reminders offers browser notification permission. Foreground reminders use the saved timestamps and still work in the app if permission is denied. Background alerts require Web Push configuration, browser support and explicit opt-in. On iPhone or iPad, install with Add to Home Screen and open from the installed icon. An offline change cannot cancel a previously scheduled server alert until the browser reconnects. Delivery times are best effort. Plan choices are account previews with no billing.

## Deploy

1. Run the [Django migrations](../backend/README.md) through Compose init. Build the web service. Keep the native API, landing page and admin on their existing hosts.
2. Serve the app at its own HTTPS origin, for example `app.curbwatch.io`. Add the hostname to `ALLOWED_HOSTS` while retaining existing hosts and `127.0.0.1` for health checks. Proxy the entire app host to the loopback web port. Preserve Host, replace X-Real-IP with the trusted client address, set X-Forwarded-Proto to https and strip untrusted forwarding headers. Keep the port private. Bypass CDN caches on API routes. Revalidate the service worker and index on every deployment. Keep `https://tiles.openfreemap.org` in the web app’s `connect-src` policy if a reverse proxy also sets security headers.
3. [Nginx](nginx.conf) serves the app and proxies selected paths to Django. The app uses [browser cookies and CSRF](../backend/API.md#browser-sessions). Never expose the Django signing key, push private key, provider credentials or native tokens to the web build.
4. For optional Web Push, provision a P-256 VAPID key pair. Use unpadded base64url of the 65-byte uncompressed point for `WEB_PUSH_PUBLIC_KEY` and the 32-byte private scalar for `WEB_PUSH_PRIVATE_KEY`. Set `WEB_PUSH_SUBJECT` to the operator contact URI. Keep both keys stable. Only the delivery worker receives the private key. Restart the API, scheduler and workers after configuration. Email recovery also requires the backend mail settings.
5. Verify the manifest, launch icons, offline use after login, locked offline restart, HTTPS sign-in, denied permissions, app updates and closed-app delivery on actual target devices. To roll back the web frontend, redeploy its previous build at the same origin. Keep the additive database migration and the native API running.

## Web error reporting

Open **Report a bug** from the bug icon on the map or from **Settings**. The signed-in web app also accepts `/#settings/report`. When you send a report, CurbWatch includes the description, account ID, first and last names, and sign-in email in Sentry Feedback. Support can use the contact email to follow up. The app omits the page URL and screenshots. It confirms delivery after Sentry accepts the report and keeps the description in the open form if delivery fails. If reporting is unavailable, the form links to the support email.

Set `SENTRY_WEB_DSN` to the **curbwatch-web** public client DSN in the ignored root `.env` or the deployment environment. Leave it empty to disable reporting. Set `SENTRY_WEB_RELEASE` to a build identifier if desired. The API uses the shared `SENTRY_ENVIRONMENT`, which defaults to `development`. Set it to `production` only in production.

Compose passes the web variables to the API. After changing them, recreate the API container and reload the PWA. No frontend rebuild is needed. The app reads the public settings from `/web-config.json` without cookies or caching. Anyone using the app can read its DSN. Never use a Sentry auth token or the backend or landing project key here. The API and [content security policy](nginx.conf) allow Sentry US ingest hosts.

The app reports uncaught Angular and browser errors with the error type, Angular error code when available, and positions in the app bundles. It omits raw messages, cookies, request data, breadcrumbs and user details. Session Replay and performance tracing are off. The app starts normally when config or Sentry is unavailable.

## Tests

```sh
npm test
npm run build
npx playwright install chromium webkit
npm run e2e
WEBKIT=1 npm run e2e
```

The browser test starts a temporary static server, serves synthetic vector tiles in Playwright, uses synthetic tickets and a generated plate image, and exercises signup, login, deep links, cross-tab logout, the installed worker, map, panel, offline stay, profile, chart and garage. Set `CW_SHOTS` to a temporary directory to capture screenshots. For Chromium integration checks only, set `PWA_URL` to a **disposable** local Compose web service with mail, push and external providers disabled. This creates a test account and a parking record. Run `sh backend/test.sh` from the repository root for the separate API and migration checks.

## NYC map performance tests

See [database and Redis results](tests/performance/backend.md) for the cross-account HTTP test and measurements.

Use a disposable local API with the NYC seed and the web dependencies and Chromium installed as above. Run from the repository root. These tests are opt-in because they read the full city repeatedly. They keep the generated data, timings and optional screenshots in a temporary directory.

```sh
out=$(mktemp -d)
docker compose exec -T api python manage.py shell --no-imports < web/tests/performance/profile.py > "$out/nyc.jsonl"
cd web
SHOTS=1 node tests/performance/run.mjs "$out/nyc.jsonl" "$out/main"
SHOTS=1 node tests/performance/summary.mjs "$out/main"
EXTRA=1 SHOTS=1 CPU=1 FRAMES=10 node tests/performance/run.mjs "$out/nyc.jsonl" "$out/extra"
node tests/performance/summary.mjs "$out/extra"
```

- `profile.py` times the overview handler through JSON rendering for a Tuesday morning. It compares the PostGIS path with Redis bypassed, the previous per-block Python method with and without scoring, and a prototype that counts blocks within projected grid cells. It verifies the complete set of paths in each activity group. The Python and grid input queries also have separate `EXPLAIN ANALYZE` timings. Gzip size estimates exclude headers. This stage excludes HTTP, authentication, network latency and compression time.
- `run.mjs` replays those responses through the map canvas at two zooms. It compares the base map alone, the current street renderer, CSS blur, a cached activity overlay, the area grid and translating a single padded canvas. `EXTRA=1` compares the original uncapped strokes with the current dense-layer settings, flat line ends and area colors with high-activity markers. Blur and area colors exist only in the test. The camera pans within the 96 px margin. The test isolates drawing from MapLibre, DOM markers, Angular change detection, fetching, zooming and cache replacement.
- The default is three runs of 30 measured frame intervals per case after warmup. Set `RUNS`, `FRAMES`, `CPU=1,4` or `CHROMIUM_PATH` to override the replay defaults. Chromium CPU throttling and viewport dimensions simulate part of the load on slower devices. Check real devices before setting a release threshold.
- `summary.mjs` pools animation frame intervals and reports mean and p95. Main time comes from Chromium task duration. CPU time sums browser processes and can exceed wall time across cores. Build time includes JSON parsing and constructing paths or buffers. Time to two subsequent animation frames includes that setup and the first draw. Neither measures physical display latency. With `SHOTS=1` on both commands the summary also checks that the two caches look closer to normal streets than to a blank activity layer.

[Design and feature plan](../docs/web-pwa-plan.md) · [Data and license notices](../THIRD_PARTY_NOTICES.md)
