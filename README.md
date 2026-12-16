# CurbWatch

The [native iOS app](ios/), [installable Angular web app](web/) and [self-hosted backend](backend/README.md) are developed here. The app supports accounts, nearby streets and an offline mode. The [API guide](backend/API.md) covers signup, sessions, city data and private records.

## Installable web app

After [setting up the backend](#start-the-backend), run `docker compose up --build -d --wait` and open [CurbWatch on localhost](http://localhost:8088/). The web app requires an account. **Log in** and **Sign up** on the [public website](http://localhost:8086/) open the corresponding form on the app’s own origin. The public demo remains available without an account. See [web setup, testing and deployment](web/README.md) for HTTPS, notifications and offline use.

## Public API and MCP

Create an API key in **Profile → API access** on the web. The [developer guide](backend/DEVELOPERS.md) covers REST, the hosted MCP server, webhook delivery and the shared free allowance. Follow the [local setup](backend/DEVELOPERS.md#local-setup) to open the Scalar reference at `/docs/`.

## Website

Open [the landing page](landing/index.html), [Privacy Policy](landing/privacy/index.html) or [Terms and Conditions](landing/terms/index.html) directly in a browser. No build or server is needed. The interactive preview uses five blocks from the app’s Syracuse snapshot, an illustrative map and a sample vehicle.

Scroll to check a block, save a spot and view a vehicle. **Try the demo** starts with ticket activity by block and time. **Join iOS beta** opens the public TestFlight invitation. Each entry in `scenes` in [demo.js](landing/demo.js) pairs the copy with a phone screen and a sequence of button taps. With reduced motion enabled, the phone shows each result immediately.

The site follows the device’s appearance by default. The sun or moon button overrides it until you switch back to the device’s current appearance. The header and browser tab share [one replaceable SVG](landing/logo.svg).

The backend image serves the same pages at `/`, `/privacy/` and `/terms/`. The [Contact us page](landing/contact/index.html) at `/contact/` also opens directly to **Report abuse** at `/contact/#report-abuse`. Sending either form requires the running Django service. Rebuild the image after editing the site. See the [operator guide](backend/README.md#contact-inquiries-and-abuse-reports) for hosting and staff permissions.

The public site and web app share [one 404 page](landing/404.html). Django and Nginx return it for missing pages, and the web app opens it for unknown links such as `/#settings/missing`. Rebuild both images after changing the page or its shared styles.

Optional [browser monitoring](backend/README.md#browser-monitoring) uses `SENTRY_LANDING_DSN` at runtime. Keep the value in an ignored environment file or deployment settings.

## Start the backend

To run a server without cloning the repository, follow [Deploy from GHCR](backend/README.md#deploy-from-ghcr). Each new release tag publishes the API, web and PostgreSQL images together. Pull `latest` or pin all three to the same Git tag with `CURBWATCH_VERSION`.

From a fresh checkout with Docker Compose and Python 3 installed, run the following commands.

```sh
python3 backend/bootstrap.py
docker compose up --build -d --wait
curl -fsS http://127.0.0.1:8086/health/
```

The bootstrap command creates a private .env once. The API starts with maps for [Buffalo](backend/README.md#buffalo), [Bethesda, Maryland](backend/README.md#montgomery-county-maryland), Syracuse, [Washington, DC](backend/README.md#washington-dc) and [New York City](backend/README.md#new-york-city). Nightly map updates and automatic ticket monitoring are on by default for all five jurisdictions. You need a CurbWatch account to add vehicles or read monitored ticket history. Saving a vehicle starts monitoring in supported locations. Monitored plates automatically gain coverage as new locations become available, except for agencies that require separate permission. Drivers can stop individual checks in Settings → Ticket monitoring. See the [operator guide](backend/README.md) for provider requirements and deployment.

Denver shows street sweeping areas and citywide ticket totals. Boulder and Colorado Springs support street search, parking stays and timers without block ticket estimates. In **Vehicles → Colorado parking tickets**, drivers can check a saved plate once with Colorado Springs Municipal Court or open Boulder’s separate street and garage forms. Denver, Aurora and Fort Collins have official ticket links. Colorado has no recurring ticket checks.

Nearby Streets selects the closest covered city for block activity, planned stays and saved parking. The iPhone map covers Bethesda, Boulder, Colorado Springs, Denver, Syracuse, New York City and Washington, DC. [Bethesda](docs/maryland-plan.md) shows weekday counts. Montgomery County monitoring submits authorized registrations directly to the public eTIMS search form over HTTPS. The first positive result still needs verification. Buffalo uses PayIt's guest API over HTTPS. A live search confirmed an empty result. Individual citation fields still need a positive example. DC ticket monitoring uses a server-side [CapSolver integration](backend/README.md#private-ticket-checks). Vehicles also links to DC DMV. NYC account monitoring uses NYC Open Data. Expect weekly publication of new tickets.

## Legacy self-hosted edition

The former web app and shared map remain available in [v0.4.0](https://github.com/DEADSEC-SECURITY/curbwatch/tree/v0.4.0) with its [deployment guide](https://github.com/DEADSEC-SECURITY/curbwatch/blob/v0.4.0/docs/deployment.md). Use a separate checkout, secrets and database for the mobile backend. There is no automatic migration from the old stack.

## License

CurbWatch is source-available under [PolyForm Noncommercial 1.0.0](LICENSE). See [NOTICE](NOTICE) for commercial licensing and [third-party notices](THIRD_PARTY_NOTICES.md) for components and data.
