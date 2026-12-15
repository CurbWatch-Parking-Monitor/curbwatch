# CurbWatch for the web

The Angular PWA uses the iPhone icon, risk data and adaptive panel layout. Log in or sign up to open the map. The landing page links to `/#login` and `/#signup` on the app origin. A valid session skips these forms. Direct links such as `/#vehicles` or `/#settings/inbox` open their destination after authentication. Click a street or use search to check a block. Use the car button to save a stay. Tap the grab handle for details, drag to change panel height, or focus the handle and press ↑ or ↓. Escape steps back. The five map controls move inside the sheet below 730 CSS pixels.

In **Today, hour by hour** or **Your stay, hour by hour**, tap a bar to inspect an hour or drag across bars to select a range. You can also hold Shift and click another hour or use Shift with the arrow keys. Each date with a ticket during the selected hours counts once. **Now** returns to the current hour. Exploring history leaves your parking duration and timer unchanged.

## Run locally

From the repository root, with Docker Compose and the [backend configuration](../backend/README.md) in place, run the following. On a new checkout, create the ignored environment file first with `python3 backend/bootstrap.py`.

```sh
docker compose --profile web up -d --build --wait
```

Open [localhost:8088](http://localhost:8088/). This starts the usual backend and workers as well as the web app. Set `WEB_PORT` to change its loopback port. For a local preview without scheduled jobs, start only the web service and its dependencies with `docker compose --profile web up -d --build --wait web`. Use disposable test data. The default API and landing page are still available on 8086.

For hot reload, run the backend and use Node 24 or 26 in this directory.

```sh
npm ci
npm start
```

Open [localhost:4200](http://localhost:4200/). The Angular development server proxies requests to 8086 and skips service worker registration. Use the production build to test offline support. Do not expose the development server.

## Data and device behavior

- Zoom out from a block to choose a city. The map uses the same available cities as Search. Select a city on the map or in the panel to return to street level. **Show all** brings the region into view. The [regional map](../THIRD_PARTY_NOTICES.md) is cached with the app and does not request external tiles. Its simplified streets are for orientation. Buffalo, DC and NYC block activity requires a connection.
- At street level, panning or zooming out keeps your selected block. In a connected area the app sends the visible map bounds rounded outward to three decimal places to [the web API](../backend/API.md#browser-sessions) as needed. The cached street grid provides context while detailed activity loads. The bundled Syracuse map works without these requests.
- Each launch or reload requires a connection to verify the browser session. Once verified, the app can keep using its local Syracuse map and timer offline until the session expires. The app offers an update when a new worker finishes installing. Close other tabs before accepting an update. The worker never saves API responses. Local storage may be evicted by the browser.
- The initial selection is the 100 block of Marshall St in Syracuse. Use the locate control to share a fix with the app. Use Settings → Nearby streets for location-based server queries. Search always includes Syracuse. It also offers Buffalo, Washington, DC and New York City when the server lists their snapshots. A remote area needs a connection. The offline map draws streets from the same snapshots and includes additional [OpenStreetMap](../THIRD_PARTY_NOTICES.md) context around University Hill. Other areas show the streets in the loaded data.
- PostgreSQL stores the garage, parking history and current timer, profile, photo and preferences. The app restores these on sign-in and foreground. Private saves require connectivity. In Settings, review earlier browser data and choose **Import and monitor**. Only the signed-in account’s previous database is read. Import removes a record from browser storage after a successful server response.
- [Server ticket checks](../backend/README.md#private-ticket-checks) are enabled by default. Saving a vehicle starts monitoring in enabled cities, including Montgomery County for eligible states. Monitoring notifications start on and can be changed on the vehicle. Refresh reads paginated account history. The initial scheduled check establishes the baseline. Open Settings → API & MCP to manage developer access. The scanner loads its worker and English model from this origin on demand. Camera access requires permission. A close-up photo or typed plate is also supported.
- Enabling reminders offers browser notification permission. Foreground reminders use the saved timestamps and still work in the app if permission is denied. Background alerts require Web Push configuration, browser support and explicit opt-in. On iPhone or iPad, install with Add to Home Screen and open from the installed icon. An offline change cannot cancel a previously scheduled server alert until the browser reconnects. Delivery times are best effort. Plan choices are account previews with no billing.

## Deploy

1. Run the [Django migrations](../backend/README.md) through Compose init. Build the web profile. Keep the native API, landing page and admin on their existing hosts.
2. Serve the app at its own HTTPS origin, for example `app.curbwatch.io`. Add the hostname to `ALLOWED_HOSTS` while retaining existing hosts and `127.0.0.1` for health checks. Proxy the entire app host to the loopback web port. Preserve Host, replace X-Real-IP with the trusted client address, set X-Forwarded-Proto to https and strip untrusted forwarding headers. Keep the port private. Bypass CDN caches on API routes. Revalidate the service worker and index on every deployment.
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

The browser test starts a temporary static server, uses synthetic tickets and a generated plate image, and exercises signup, login, deep links, cross-tab logout, the installed worker, map, panel, offline stay, profile, chart and garage. Set `CW_SHOTS` to a temporary directory to capture screenshots. For Chromium integration checks only, set `PWA_URL` to a **disposable** local Compose web service with mail, push and external providers disabled. This creates a test account and a parking record. Run `sh backend/test.sh` from the repository root for the separate API and migration checks.

[Design and feature plan](../docs/web-pwa-plan.md) · [Data and license notices](../THIRD_PARTY_NOTICES.md)
