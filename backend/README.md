# Running CurbWatch on your server

Use Docker Compose with support for inline config content and Python 3 for one-time key generation. Keep this stack separate from the legacy edition.

## Deploy from GHCR

The [image workflow](../.github/workflows/publish-images.yml) runs when a new version tag is pushed. It builds and starts all three Linux amd64 images together before pushing them to GitHub Container Registry. A tag such as `v1.2.3` publishes that exact version. The highest stable version also gets `latest`. Use a suffix such as `v1.2.3-rc.1` for prereleases. The tag name determines this at push time, before any GitHub Release metadata is needed. Older tags from before this workflow have no images.

| Image under `ghcr.io/curbwatch-parking-monitor/` | Services |
| --- | --- |
| `curbwatch-api` | API, public site, migrations, MCP, workers and scheduler |
| `curbwatch-web` | Web app and Nginx |
| `curbwatch-postgres` | PostgreSQL, PostGIS, pg_partman and database setup scripts |

The workflow uses the repository's `GITHUB_TOKEN`. [GHCR packages start private](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry). For private images, run `docker login ghcr.io -u YOUR_GITHUB_USERNAME` on the server and enter a classic token with `read:packages` from an account with access to all three. Public images allow anonymous pulls.

### First install

In an empty directory, choose `latest` or replace it with a published tag including the `v`. The API image includes the matching Compose file and key generator.

~~~sh
version=latest
api=ghcr.io/curbwatch-parking-monitor/curbwatch-api:$version
docker pull "$api"
docker run --rm "$api" cat /compose.yaml > compose.yaml
mkdir -p backend
docker run --rm "$api" cat bootstrap.py > backend/bootstrap.py
python3 backend/bootstrap.py
printf 'CURBWATCH_VERSION=%s\n' "$version" >> .env
docker compose up -d --wait
docker compose exec -T api python -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8000/health/').read())"
~~~

Follow [server setup](#server-setup) before serving traffic. The standalone deployment needs only `compose.yaml` and your private `.env` after bootstrap. In a source checkout, use `docker compose -f compose.yaml` to select the published images explicitly. Otherwise Compose also loads [compose.override.yaml](../compose.override.yaml) for local builds.

### Updates

Back up the database and `.env` first. Keep the same Compose project name, volumes and credentials when switching from a checkout. Set `CURBWATCH_VERSION` in `.env` to the desired release tag or keep `latest` for the newest stable build. Run these commands from the standalone deployment directory.

~~~sh
docker compose pull
docker compose up -d --pull never --wait
~~~

If a release changes the service definitions, refresh `compose.yaml` from that release before updating. Use the first install's `version`, `api` and `docker pull` commands, then run `docker run --rm "$api" cat /compose.yaml > compose.yaml.new && mv compose.yaml.new compose.yaml`. Keep your existing `.env`. Pinning an older image does not undo database migrations.

## Build from source

Run these commands at the repository root.

~~~sh
python3 backend/bootstrap.py
docker compose up --build -d --wait
docker compose ps
docker compose exec -T api python -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8000/health/').read())"
curl -fsS http://127.0.0.1:8086/api/v1/cities/
~~~

Bootstrap refuses to overwrite an existing .env. Protect this file and back it up separately. The PostgreSQL and RabbitMQ passwords initialize their volumes only once. Changing .env alone will not rotate an existing database or broker credential.

The one-shot extensions service installs pg_partman into the database using the database owner. The init service applies migrations and loads bundled maps for Bethesda, Boulder, Buffalo, Colorado Springs, Denver, Syracuse, Washington, DC and New York City. It skips each city already in the database, preserving existing maps during upgrades. Startup needs no municipal network access. Both services exit with code 0 on success. The API uses Gunicorn and Django REST Framework. PostgreSQL with PostGIS stores accounts, history, street geometry, snapshots, scheduled work and notifications. RabbitMQ delivers jobs and Redis holds temporary rate-limit counters and a bounded cache of public city map layers. The API and workers use a separate non-superuser database role.

The web overview shares a complete city layer only after a second request within ten minutes for the same published revision and local time window. Redis holds up to eight gzip payloads of at most 2 MiB each for 30 minutes, plus small lookup entries. A new map revision gets a different identity. Partial views run directly in PostGIS. Map cache keys and values exclude request bounds, accounts and parking information. See the [backend map benchmarks](../web/tests/performance/backend.md).

The [public API and MCP guide](DEVELOPERS.md) covers web-only access management, the developer OpenAPI contract, plan limits, reverse proxy routes and webhooks.

## Street map files

Migration 0028 publishes existing maps as authenticated, content-addressed files.
Init imports missing maps. Do not route or mount the old street tile directory.
Use the authenticated catalog in [the API guide](API.md). The container health
probe is loopback-only. Keep the scheduler and imports worker running.

Ordinary polls journal changed ticket records and update affected blocks. A
new source network, missing placement baseline or incompatible coverage needs
a fresh comparison. The first import of an older archive establishes that
baseline. One-off recomputes preserve the import cursor, baseline and pending
changes. Check the city timestamps and task history for completion. Workers
retry abandoned requests after 35 minutes. A failed rebuild keeps the previous
publication available and can be requested again.

## Friends

Apply migrations `0017_friends`, `0018_social` and `0019_social_push` before starting the updated API and workers. The Compose init service handles migrations. Friends works with the existing app sessions and queues. No activation step is required. Use the same release for API, scheduler, checks and delivery workers. The checks worker records coverage from successful lookups, the hourly social task checks milestones, and normal dispatch expires invitations and buddy timers.

The [client guide](FRIENDS.md) covers both transports. The web client must consume `/#settings/friends/<token>` on the configured `WEB_ORIGIN` to open invitations. Keep fragments, request bodies and private responses out of logs and client caches. Friends is excluded from the developer API, MCP and webhooks.

## Public website

WhiteNoise serves the public landing page at `/`, the privacy policy at `/privacy/` and the terms at `/terms/` without a sign-in or database query. After starting Compose, open [the local site](http://127.0.0.1:8086/). Only put public assets in `landing/`. When adding a file, include it in `backend/Dockerfile.dockerignore` and rebuild the image.

The **Log in** and **Sign up** links redirect through `/app/login/` and `/app/signup/` to `WEB_ORIGIN/#login` and `WEB_ORIGIN/#signup`. Set `WEB_ORIGIN` to the web app’s HTTPS origin. The default is `https://app.curbwatch.io`. On loopback, the default opens `http://localhost:8088` using `WEB_PORT` if set. With separate static hosting, forward both redirect paths to Django or configure equivalent redirects.

The iPhone app opens both documents on the same HTTPS origin as the mobile API. Make sure the reverse proxy forwards the two document paths and site assets. Keep the admin route restricted. To host the site separately, serve the contents of `landing/` with directory indexes and keep the legal URLs on the API origin reachable.

The included text describes the CurbWatch service. Before publication, review it against the operator’s identity, contact address, enabled providers, retention practices and deletion process. Update it for any independently operated service.

### Contact inquiries and abuse reports

Deploy the landing assets and Django routes together. Apply migration `0016_contact_inboxes` before accepting submissions. WhiteNoise serves `/contact/` and the direct link `/contact/#report-abuse`. With a separate static host, forward **GET** and **POST** at `/contact/submit/` to Django on the same HTTPS origin. Preserve Host, Origin, cookies and the CSRF header. Disable caching for this endpoint. Keep the client address forwarding settings described below.

Neither form needs sign-in. The browser gets a fresh CSRF token, then posts the selected form. A successful write returns HTTP 201 and a random reference number. There is no public report lookup. Each form allows five requests per hour per source IP using a keyed digest in the cache. The contact page omits analytics. The database stores the submitted answers, workflow status, timestamps and internal notes until authorized staff delete the record.

In Django admin, filter by **New**, open a reference, and change the status to **In review**, **Resolved** or **Spam**. Staff can search by the reference number. Original submissions are read-only. Grant only the relevant permissions.

| Queue | Read submissions | Update status and internal notes |
| --- | --- | --- |
| Abuse reports | `core.view_abusereport` | `core.change_abusereport` |
| Contact inquiries | `core.view_contactinquiry` | `core.change_contactinquiry` |

Review the queues directly. Submitting sends no emails. Only reply to an abuse report using a safe address supplied for that purpose. Avoid disclosing reporter details to the subject of a report. Treat reports as allegations to investigate. They neither create automated plate flags nor change account access. The [plate review queue](#reviewing-plate-activity) remains separate.

### Browser monitoring

Set `SENTRY_LANDING_DSN` to the **curbwatch-landing** public HTTPS client DSN in the ignored root `.env` or your deployment environment. Leave it empty to disable monitoring. Optionally set `SENTRY_LANDING_RELEASE` to the deployed version. Recreate the API container after changes with `docker compose up -d --no-deps api`. A separate ignored file can be loaded with `docker compose --env-file .env --env-file .env.landing up -d --no-deps api`.

The browser reports `production` on `curbwatch.io`, `www.curbwatch.io` and `api.curbwatch.io`. Localhost, loopback, private IPv4 addresses and `.local` hosts always report `development`. Other hosts default to `development` unless you set `SENTRY_ENVIRONMENT=production`. Only development gets the fallback release `curbwatch-landing@local`.

The browser reads public configuration from `/site-config.json`. Never supply an auth token, secret key or backend DSN. Standalone static hosting needs to provide the same JSON alongside `monitoring.js` to enable reporting. Direct file previews skip monitoring. If you use a content security policy, allow scripts from `https://browser.sentry-cdn.com` and connections to the landing DSN’s ingest origin.

All traces are sampled. The site reports JavaScript errors, page performance and named interactions. Filter `ui.action` spans by `source` to distinguish visitor actions from the simulated phone taps. Production error messages are filtered. Session Replay and console capture are off. Run the demo and check the development environment in Sentry before enabling production.

## Server setup

- The API, MCP and optional web app bind to loopback on PORT (8086), MCP_PORT (8087) and WEB_PORT (8088). Add the API and web hostnames to ALLOWED_HOSTS as a comma-separated list, keeping 127.0.0.1 for the health check.
- Put a TLS reverse proxy on the same host. Forward Host and overwrite X-Forwarded-Proto and X-Forwarded-For with the actual scheme and client address. The API expects one trusted proxy. Redirect HTTP to HTTPS, apply request limits at the proxy, and keep authorization headers and request bodies out of logs.
- Create a staff account with `docker compose exec api python manage.py createsuperuser`. Use /admin/ over HTTPS for account administration and operations. Restrict admin access to trusted operators.
- See the [mobile API](API.md) and the [staff Scalar reference](https://admin.curbwatch.io/admin/api-docs/). The admin index links to the reference. Serve the page, its local Scalar bundle and OpenAPI JSON through the admin gateway only. Keep the native schema at `/api/schema/` off public proxies. The public developer reference remains at `/docs/`. Configure the delivery worker and mail provider for [email verification](API.md#email-verification).
- Back up .env and the database to protected storage. Test a restore separately before upgrades. Database dumps include private locations and ticket history.

~~~sh
umask 077
mkdir -p data
docker compose exec -T db pg_dump -U postgres -Fc curbwatch > "data/curbwatch-$(date -u +%Y%m%dT%H%M%SZ).dump"
~~~

Use `docker compose down` to stop the project, retaining its named volumes. Avoid deleting volumes. After changes run `docker compose up --build -d --wait`. For diagnostics use `docker compose logs --tail 100 init api scheduler imports checks delivery`.

### Admin overview

The CurbWatch dashboard at `/admin/` uses the same permissions as the record lists. **Monitored vehicles** counts each plate and issuing state once across all supported cities and active accounts. Muted vehicles still count. A saved car with no monitoring subscriptions does not. Select the total to see the individual subscriptions by city and account. The other totals count records in their respective lists. Search navigation by section or record type.

- **Activity** counts parking stays by start time and notifications by creation time. Choose 7, 14 (default) or 30 UTC calendar days, including today so far. **View data** shows the daily counts. Deleted records no longer contribute.
- **Celery runs** groups runs started in the preceding 24 hours by their current state. Select a state to inspect those runs. **View all** opens the full retained history.
- **Review queues** links to new inquiries, new abuse reports and unreviewed plate flags. **My recent actions** shows your own admin history for records you can view.

### Event analytics

Open **[Event analytics](/admin/analytics/)** in the admin sidebar and choose 7, 14 (default) or 30 UTC days. The totals cover new accounts, distinct active accounts, session starts and client events. New accounts use the registration date independently of event uploads. Staff and inactive accounts are excluded. **View data** shows the daily breakdown.

The page shows daily and trailing 7- and 30-day active accounts, usage by platform, block activity viewers by city, client event volumes and the ordered parking journey. Each account counts once per window or category across devices. A foreground start or deliberate action counts as active use. A scheduled reminder or automatic operation alone does not. The journey counts sessions opened on completed UTC dates that reached each step in order within 30 minutes. A parking choice is a client observation. Use **Activity** for stays saved to the server.

Superusers have access after migration. Other active staff need both `core.view_analyticsreport` and `core.view_user`. City counts also require `core.view_city` and the parking journey requires `core.view_stay`. The report uses the [first-party event catalog](https://admin.curbwatch.io/admin/api-docs/analytics/) and exposes no individual event records. It counts signed-in activity even for one account. Dates before the first retained event have no usage history. Rolling counts include the available portion of each window, including today so far. Offline uploads can revise the preceding seven days.

The API image collects the admin styles, shared logo and Inter font under `/static/admin/`. The dashboard uses local assets and database aggregates without a separate analytics service.

### Managing accounts and records

Sign in at `/admin/`. A superuser can assign the built-in **View**, **Add**, **Change** and **Delete** permissions per record type under **Groups** or on an individual staff account. Review existing grants before rollout. Write permissions on formerly read-only pages now take effect. These pages may show plates, addresses, ticket details and precise parking locations.

For vehicle support, grant `core.view_user`, `core.view_vehicle` and whichever of `core.add_vehicle`, `core.change_vehicle` and `core.delete_vehicle` the operator needs. Account editing is separate. Only superusers can grant privileges or edit staff accounts. Django requires both Add and Change user to create users.

1. Open **Users**, search by email and select an account. **Monitored vehicles** lists one row per city subscription. Local-only vehicles are unavailable to the server.
2. Use **Add monitored vehicle** to enroll an authorized plate in one city. Choose a license type only for NYC. A new city inherits the existing alert preference for that account, plate and state.
3. Use **Edit** to change alerts across the registration's cities. Muting cancels pending alerts and keeps ticket history. Changing the city, plate, state or license type requires confirmation and starts a fresh check. It clears that monitor's old tickets, notifications, deliveries, check results and developer access. To keep history for an existing registration, add a separate monitor.
4. Use **Delete** to remove one city's monitor. Check the related records listed before confirming. Deleting a monitor or resetting its history requires Delete permission for any affected tickets, notifications and deliveries. Remove protected parking stays separately before deleting a user.

**Garage cars** are the driver’s saved entries. Their registration and name are independent of city monitors. Correcting a saved registration clears its previous device lookup history. **Driver settings** updates profile preferences while preserving server-managed fields.

The related links open filtered lists or start new records with the parent selected. Owners of existing private records are fixed. Open a monitor to add a ticket, then open a ticket to add a notification. An inbox entry alone sends no email or push. Provider checks may replace manual ticket edits.

### City data and operations

On **Cities**, use **All cities** above the table to recompute blocks, run all imports or check plates across every eligible city. Review the totals and confirm once. Each action skips unsupported cities and work already queued or running. Each affected city gets its own history entry.

For a single city or monitor, use the **Run** column or open the record and select an action beside **History**. The same permissions apply to individual and all-city actions.

| Location | Action | Required permissions |
| --- | --- | --- |
| Cities | **Recompute all blocks** rebuilds activity, map files and summaries from stored blocks without fetching tickets. Issuers without maps show an explanation. | Change city and change street block |
| Cities | **Run full import** rechecks all available public history and rebuilds the map, even outside the nightly window. Large imports can take hours. | Change city, Add/Change/Delete street block and Add/Change public violation |
| Cities | **Check all plates** checks enrolled vehicles on active accounts in this city. The confirmation shows eligible monitor count before grouping matching lookups. | Change city and Change monitored vehicle |
| Monitored vehicles | **Check plate** checks one saved enrollment in its city. Search by plate or account email to find the record. | Change monitored vehicle |

**Run full import** uses the available source for that city. Boulder and Colorado Springs reload bundled streets. Denver refreshes its map and citywide totals. These three sources contain no individual public violations. For issuers without a public archive importer or cities without recurring lookups, the action explains the limitation before any work is queued.

**Public violations** lists saved municipal records. An empty archive can coexist with seeded maps. Refresh the list to see newly committed batches while the full import continues.

The scheduler picks up requests every minute using the existing providers and workers. Pending work survives retries. Already queued or running checks are skipped. Check **History** for the staff request and **Celery runs** for worker outcomes. Public imports and private checks run separately. Plate checks keep the driver's alert preferences, can incur DC lookup charges and query NYC even when the latest release is unchanged.

- **Cities** accepts a validated v1 JSON or JSON.gz snapshot. Creation also needs Add street block. Replacing a map requires Add, Change and Delete street block. A snapshot supplies the name, time zone and coverage. You can also edit the name, time zone and next check without uploading a file.
- **Street blocks** uses the v1 block format and updates the published map and revision. A city must retain at least one block. **Public violations** takes a municipal source record, extracts the ticket identity and date, and refreshes archive counts and rankings. Activity maps reflect archive corrections on the next applicable rebuild. Later imports can replace manual changes. An archive, stay or monitor referencing a city prevents its deletion.
- To register a **Push device**, open the user and choose an active session without an existing device. New tokens and web subscriptions are write-only. Session identifiers and one-time codes stay hidden. **Deliveries** default to cancelled. Selecting Pending can send a real email or push when due. Only the account flows can issue password reset and email verification deliveries. Staff cannot edit them.
- Editing **Celery runs** changes recorded history only. It does not execute, retry or stop work.
- Open **Celery runs** to filter worker executions by task, state, queue, time or worker. Search for a task ID to see its timing and outcome. A scheduled retry can be a refresh or delivery that caught a provider error and backed off. Delivery summaries count outcomes across the whole batch. Select **Inspect workers** for a fresh snapshot of responding workers, queues and active, reserved and scheduled tasks. The configured Beat schedule appears below. This screen requires `core.view_taskrun` and supports inspection only. It excludes messages still waiting in RabbitMQ.
- The usual Compose rebuild applies migration 0005 and updates the workers. Run history starts when the updated workers execute tasks. Dispatch removes runs older than seven days and marks runs missing a completion after an hour as **Completion unknown**. Task arguments, raw results, exception messages and tracebacks are excluded from history.

### Reviewing plate activity

Apply migration `0015_plate_activity` before starting the updated API and scheduler. Accounts can save five garage vehicles and monitor five active registrations. Existing records count toward both limits. The rolling limits start with new activity after deployment. Accounts already over five keep their existing registrations and can stop monitoring. The first subscription for a plate and state counts as one addition, even across cities and NYC license types. Stopping the last subscription frees a spot. The account can add three registrations per hour and five per 24 hours, including restarts. Removing only a local copy leaves subscriptions unchanged.

Open **Plate reviews** in Django admin and filter **Reviewed at** for records with no date. Each row summarizes one account and reason at the time it was flagged. The following patterns trigger review in a rolling 24 hours.

- At least three additions and three complete stops, including repeats of the same registration.
- At least five distinct plate numbers added.

The queue records possible misuse. A household registering several vehicles can also reach a threshold. Review the counts alongside any reported incidents before taking action. To acknowledge a flag, select it and choose **Mark selected flags as reviewed**. Grant `core.view_platereview` to read and `core.change_platereview` to acknowledge. A later qualifying event reopens the row. Flags never automatically suspend an account.

The dispatch task prunes activity after 24 hours and review summaries 30 days after the latest flag for each reason. Activity contains timestamps, event kinds and account-specific keyed digests for additions. Review summaries contain counts without digests. Neither table stores raw plates, ticket details or locations. The ordinary monitoring records have a separate lifecycle. Removing a car from the garage and staff maintenance actions are outside the customer activity counters.

### Upgrading an existing archive

Take a database dump first. The first migration to monthly partitions copies the archive inside a transaction and needs space for both tables, indexes and write-ahead logs. Schedule a maintenance window because it locks the archive. Stop the old application containers before migrating to avoid running the old importer against the new table.

~~~sh
docker compose stop scheduler imports checks delivery api
docker compose up --build -d --wait
docker compose logs extensions init
~~~

Keep the same project name and volume. To restore a dump into a fresh test instance, use an empty database created from template0 with the application role and extension files available. The PostGIS image preinstalls schemas in its default database that otherwise conflict with a full restore.

## Scheduled jobs

The scheduler starts public imports at 03:00 in each registered city’s time zone and allows retries until 06:00. A missed window waits for the next night. The last validated map stays available if a download or validation fails.

A signed-in driver can confirm a garage registration for Buffalo, Montgomery County, Syracuse, Washington, DC and New York City. Checks run about hourly except in NYC, which follows publication updates. Drivers can stop monitoring for a plate across all locations in Settings. Signed-out garage entries stay local. Baltimore and the seven Maryland Passport agencies each require separate confirmation.

One Celery Beat scheduler queues a scan every minute. Due records have a claim ID and deadline in PostgreSQL. A crashed delivery becomes eligible again after 35 minutes. A failed operation backs off from 2 minutes to at most an hour. Duplicate deliveries cannot commit against a replaced claim.

### Full public history

New installations serve eight bundled maps immediately. Boulder and Colorado Springs use static street maps. The first public sync populates **Public violations** with individual parking tickets. Keep the city records, public archive and migration 0011's import state together when backing up. Private vehicle checks use a separate table and schedule.

| City | First load | Later nightly checks |
| --- | --- | --- |
| Denver | Match public street segments to sweeping areas and load the latest year of citywide counts. | Compare revisions for all three sources and rebuild the map if any change. |
| Montgomery County | Archive the fiscal year available in [DOT Parking Tickets](https://data.montgomerycountymd.gov/d/uyb2-cfmc). | Check release timestamps for tickets, roads and urban districts. Compare daily totals and download changed dates. Reload a fiscal year on rollover, first inventory or a street or district change. Keep earlier years. |
| Syracuse | Load [2007–2022](https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/Parking_Violations_2007_2022/FeatureServer/0) by year, then the [current feed](https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/Parking_Violations_2023_Present/FeatureServer/0) including undated tickets. | Check each layer's revision separately. A new modern release fetches the latest partial date, new dates, the status window, undated records and earlier months with changed counts. A replacement historical layer refreshes its affected years. |
| Buffalo | Load [parking summonses](https://data.buffalony.gov/Transportation/Parking-Summonses/yvvn-sykd) from January 2007 through the last closed month. Checkpoints within each year record the next unfinished date. | Compare revisions and daily counts, including coordinate availability. Revisit changed historical years and only the changed dates in the recent inventory. |
| Washington, DC | All published monthly tables from [January 2009](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Violations_Parking_2009/MapServer) through the latest complete month. | Check the latest 13 complete months and any gap since the last import. Fetch missing months and changes in counts or URLs. Within the status window also check the latest municipal edit time and refresh dispositions when it changes or is unavailable. |
| New York City | Every issuance file from [FY 2014](https://data.cityofnewyork.us/d/jt7v-77mi) onward. Include parking summonses dated through today, earlier postings and undated records. Exclude camera and other nonparking codes. | Check file revisions and compare daily counts. Reconcile changed dates across all overlapping files. |

In **Cities**, **Ticket status lookback days** controls how far back nightly imports refresh existing public outcomes. A value of 120 includes today in the city’s time zone and the 119 preceding issue dates. Leave it blank (database `NULL`) to skip status refreshes. New tickets keep their published status even when discovered late. Undated tickets have no refresh window. Normal imports can still reconcile source corrections, date moves and withdrawals in verified ranges. An explicit **Run full import** reconciles all available history, including old statuses.

Migration 0029 and normal setup use 120 days for [Syracuse](https://services6.arcgis.com/bdPqSfflsdgFRVVM/ArcGIS/rest/services/Parking_Violations_2023_Present/FeatureServer/0) (`status`), [DC](https://maps2.dcgis.dc.gov/dcgis/rest/services/DCGIS_DATA/Violations_Parking_2026/MapServer/9) (`DISPOSITION_DESC`) and [Baltimore](https://services1.arcgis.com/UWYHeuuJISiGmgXx/arcgis/rest/services/Finance_Parking_Fines/FeatureServer/0) (`GeneralStatus`, retained as the original code). These are municipal outcomes. They do not establish payment or update personal alerts. Other cities default to blank. [NYC issuance files](https://data.cityofnewyork.us/d/pvqr-7yc4), Buffalo and Montgomery County lack status updates. Denver reports totals, and the other locations have no individual public ticket import. Replacing a map preserves the configured window.

Run these commands after migrations to start immediately, outside the nightly window. Use the imports worker with access to the municipal endpoints, writable temporary and cache directories, enough space for the database, staging and WAL, and sufficient memory for the street index and map.

~~~sh
docker compose exec imports python manage.py sync_city us-ny-syracuse
docker compose exec imports python manage.py sync_city us-ny-buffalo
docker compose exec imports python manage.py sync_city us-dc-washington
docker compose exec imports python manage.py sync_city us-ny-new-york-city
~~~

The normal command or first scheduled sync backfills missing history automatically, including upgrades from a shorter archive. No start date is required. The current activity map stays live during the backfill. The archive retains tickets as they age out of the map. Size storage for the entire collection, indexes, staging and database logs before the first import.

The scheduler reserves up to two city imports at a time and renews each claim when processing starts. Buffalo and Montgomery County group whole dates up to about 20,000 records. Large DC layers use three local days at a time and verify the completed monthly total. NYC checkpoints its full inventory one fiscal file at a time, then reconciles whole dates up to about 60,000 records. A single high-volume date stays together.

NYC uses daily volume to avoid selecting a partial month at the end of the feed. Within the selected 52 weeks, days below 5,000 records trigger a direct recount in each contributing fiscal file. Missing dates, dates absent from their own fiscal file and count mismatches stop the batch. The next retry reuses saved inventories while the source versions match. The importer checks raw row counts before saving each parking summons once per batch. Exact repeats count once in the archive. If fiscal files overlap, the later fiscal year takes precedence. Conflicting records within a single file stop the batch.

In **Cities**, **Import status** shows the last batch or retry reason. In **Celery runs**, filter the imports queue and search for the city code. A task records its stage before downloading and before writing. A missing completion retains that stage. Retries include the error type, code location, retry delay and a safe validation reason or HTTP status when available. Raw provider messages are excluded. A pending full request continues automatically after an upgrade.

Each batch saves verified tickets and its checkpoint in one transaction. The command continues until completion. A scheduled task saves one batch and becomes due again during the nightly window. Large backfills can span multiple nights. After an interruption, repeat the normal command or allow the next scheduled pass to resume. Check **Celery runs**, **Cities** and the published `summary.history` for progress. Only the final validated batch records a successful sync. A bundled map carries no ticket checkpoint.

For a manual inventory check, `--since YYYY-MM-01` extends DC count checks to an older month or forces a new NYC inventory. Use `--full` for a complete reconciliation, including older corrections that leave counts unchanged. This can be a large download.

A ticket number is unique within its city. Corrections keep the same internal ID. Withdrawn rows remain stored with `in_feed=false`. Only a range fully read from the source can retire missing tickets. Public maps contain no ticket numbers. All dispositions count toward issuance activity. Tickets without a usable location remain in the archive. PostgreSQL caches monthly counts, category totals, sums and counts of known fines, and weekday-hour masks. Changed dates, moved tickets, clipped boundary months and street network changes invalidate the relevant totals. Unchanged feeds skip ticket downloads and map builds.

### City ticket leaderboards

Migration `0014` creates internal reporting tables. The next `sync_city` or scheduled import summarizes existing records one month per transaction, starting with the local archive. It resumes after interruption. No extra municipal downloads are needed for tickets already carrying the relevant data. Older NYC imports that omitted issuer codes need the [issuer backfill](#ticket-issuer-identifiers) for those codes. A bundled map alone cannot populate rankings.

Read the saved rankings from the command line. Each result includes the actual start and end dates. The default is ten entries for the week.

~~~sh
docker compose exec api python manage.py leaderboard us-ny-new-york-city issuers --period week
docker compose exec api python manage.py leaderboard us-ny-syracuse most-ticketed --period month
docker compose exec api python manage.py leaderboard us-dc-washington least-ticketed --period day --limit 20
~~~

| Period | Included issue dates |
| --- | --- |
| `day` | Latest complete local day covered by the city's published map |
| `week` | Seven days through that date, inclusive |
| `month` | Thirty days through that date, inclusive |
| `all` | All dated records currently in the municipal feed, including newer partial days |

Always display the dates alongside results. The latest complete day can be weeks behind today. Count each dated municipal ticket once per city regardless of its outcome or how many accounts monitor the plate. Withdrawals leave the rankings. A badge number takes precedence over an officer ID. The identifier type is part of the grouping key. Missing identifiers are skipped. Issuer rankings stay internal to the database and management command. The public [weekly street rankings](API.md) at `GET /api/v1/streets/leaderboards/` expose only dates, city and street labels, violation categories, counts and ties. Run the normal city sync to populate the boards before testing Discover.

The normal sync also publishes up to three weekly category facts for Discover. The citywide total includes all matching public tickets in the seven-day window, even if a location cannot be resolved. The featured street has the most matched tickets in that category, with alphabetical ordering for ties. Publication favors distinct streets. NYC code 20 covers no parking, 46 double parking, 21 street cleaning and 40 hydrants. Other feeds use their local violation categories. Account tickets never enter these counts. Existing cities receive facts at their next leaderboard publication after migration.

Street counts combine blocks using the printed street name and the current city street list. NYC preserves boroughs and DC requires a quadrant. Unmatched or ambiguous names are excluded. Street counts can differ from the map, which also requires block placement and a usable time. A previously active street on the current map can show zero for a shorter period. If no streets match for that city and period, the board is empty. Use **most ticketed** and **least ticketed** for these counts. The archive does not measure parking volume, legal spaces or time parked.

`core_ticket_leaderboard` stores precomputed ranks. Equal counts share a rank. Sort ties by kind and label to keep pages stable. The indexes cover the ordering for top and bottom lists.

~~~sql
SELECT most_rank, kind, label, tickets, starts_on, ends_on
FROM core_ticket_leaderboard
WHERE city_id = 'us-ny-new-york-city' AND board = 'issuers' AND period = 'week'
ORDER BY most_rank, kind, label LIMIT 10;

SELECT fewest_rank, label, tickets, starts_on, ends_on
FROM core_ticket_leaderboard
WHERE city_id = 'us-ny-syracuse' AND board = 'streets' AND period = 'month'
ORDER BY fewest_rank, kind, label LIMIT 10;
~~~

Imports replace only the affected local dates in `core_ticket_daily`, including both sides of a date correction. They apply the difference to `core_ticket_totals` and publish rankings after the city finishes its batches. During an import the previous leaderboard remains available. Daily rows with `kind = 'total'` track archive coverage. Avoid summing across kinds, since a ticket can contribute to coverage, issuer and street counts. For custom dates, query the daily table directly.

~~~sql
SELECT kind, label, sum(tickets) AS issued
FROM core_ticket_daily
WHERE city_id = 'us-ny-new-york-city' AND kind IN ('badge', 'officer')
  AND issued_on BETWEEN DATE '2026-09-01' AND DATE '2026-09-14'
GROUP BY kind, label ORDER BY issued DESC, kind, label LIMIT 10;
~~~

### Querying monthly partitions

Keep monthly range partitions with a city and date index inside each partition. Nearby reads use the separate PostGIS geography index on blocks. Consider city subpartitions only when measurements show large monthly partitions are slowing city-specific archive work or maintenance.


The PostgreSQL 17 image bundles [pg_partman](https://pgxn.org/dist/pg_partman/doc/pg_partman.html) 5.5.1. Celery Beat schedules daily maintenance on the imports queue. PostgreSQL keeps four months ready ahead of time. Imports also create missing calendar months before writing any historic or future-dated records. Only undated tickets need the default partition. Retention stays disabled.

Query the parent table directly. Use the city code and a range on the original issued_on column so PostgreSQL can skip unrelated months. For example, this query returns all outcomes for October.

~~~sql
SELECT status, count(*)
FROM core_publicviolation
WHERE city_id = 'us-ny-syracuse' AND in_feed
  AND issued_on >= DATE '2026-10-01' AND issued_on < DATE '2026-11-01'
GROUP BY status;
~~~

PostgreSQL requires [unique constraints on a partitioned table](https://www.postgresql.org/docs/17/ddl-partitioning.html#DDL-PARTITIONING-DECLARATIVE-LIMITATIONS) to include the partition key. The unpartitioned core_violationkey registry assigns a stable ID to each city and ticket number. A deferred foreign key ties each feature to that ID and its current issue date. The importer can move a corrected record between months without changing its ID. Use sync_city for writes. The Django PublicViolation model is a read projection and its global uniqueness is enforced across these two tables.

To check the schedule and routing, run the following in `docker compose exec db psql -U postgres -d curbwatch`.

~~~sql
SELECT partition_interval, premake, retention, maintenance_last_run
FROM partman.part_config WHERE parent_table = 'public.core_publicviolation';
SELECT count(*) AS misplaced FROM core_publicviolation_default WHERE issued_on IS NOT NULL;
~~~

### New York City

The default map covers all five boroughs under `us-ny-new-york-city`. See the [placement report](../docs/new-york-city-plan.md#implementation-results) for coverage and limitations. For an independent check, run `docker compose run --rm imports python manage.py audit_nyc`. Supply `--write-seed /output/new-york-city.json.gz` with a mounted output directory to save a candidate. The command reads public inputs and writes no database records. Run `docker compose run --rm imports python manage.py sync_city us-ny-new-york-city` to check for an update manually.

NYC archives parking summonses from the issuance files even when no matching block is found. The archive uses the public issuance fields selected in `nyc_source.ISSUE_COLUMNS`, excluding vehicle identifiers. Camera and other unsupported codes are excluded. No payment status is inferred from issuance. The imports worker caches compressed exports for retries. An optional server-only `NYC_APP_TOKEN` can be supplied to the imports and checks workers.

For each authorized registration, the worker checks release metadata every six hours, sharing cached metadata for 30 minutes. It queries an exact plate, state and license type after a release or after seven days without a successful reconciliation. The [city schedule](https://catalog.data.gov/dataset/open-parking-and-camera-violations) lists Sunday for new and open tickets and Tuesday through Sunday for status updates. The first successful lookup saves a baseline. Later new parking summonses and status or balance changes can trigger configured alerts. Unrecognized descriptions and camera violations are excluded. Missing rows keep their last recorded details. Disable the NYC flag to pause checks and new enrollments while preserving history.

### Ticket issuer identifiers

Both `core_publicviolation` and `core_ticket` have optional text columns for `badge_number` and `officer_id`. Each importer uses only its own source. The NYC archive stores the [issuance dataset](https://data.cityofnewyork.us/d/pvqr-7yc4) field `issuer_code` in `officer_id`. A badge number requires a separate explicit field. The Syracuse and DC public layers currently supply neither. Agency and precinct codes are ignored. A later valid value can correct an identifier. A missing value preserves the last known identifier.

Migration `0013` adds nullable columns without downloading data. To fill previously imported NYC rows, run `docker compose exec imports python manage.py sync_city us-ny-new-york-city --full` after migration. This can be a large download. The map, client responses and ticket alerts omit both identifiers. Identifier corrections alone do not trigger notifications.

For each authorized registration, the worker checks release metadata every six hours, sharing cached metadata for 30 minutes. It queries an exact plate, state and license type after a release or after seven days without a successful reconciliation. The [city schedule](https://catalog.data.gov/dataset/open-parking-and-camera-violations) lists Sunday for new and open tickets and Tuesday through Sunday for status updates. The first successful lookup saves a baseline. Later new parking summonses and status or balance changes can trigger configured alerts. Unrecognized descriptions and camera violations are excluded. Missing rows keep their last recorded details. Disable the NYC flag to pause checks and new enrollments while preserving history.

### Private ticket checks

The scheduler checks for new ticket providers every minute. It processes up to 100 active accounts per pass and schedules new subscriptions through the normal check queue. Drivers do not need to sign in or save a plate again. Each location starts with a fresh ticket baseline and inherits the registration’s alert preference. Expansion leaves account limits, earlier check times, saved tickets and developer grants unchanged. A map alone never starts checks. Baltimore City and the seven Maryland Passport issuers retain their separate consent requirements.

Earlier versions did not record individual stops. Migration `0024_monitoring_coverage` treats locations with at least one subscription as established and preserves drivers’ choices there. Installed locations with no subscriptions count as new. For example, a deployment monitoring plates in Syracuse, DC and NYC gains eligible checks in Buffalo and Montgomery County if neither location has subscriptions yet. Each registration remembers the locations already considered, including those the driver later stops. Removing the last subscription ends automatic coverage. NYC checks require a valid license type supplied by the driver.

Run one checks worker with concurrency one for Syracuse request spacing. Syracuse searches by plate alone. The local state field cannot disambiguate matching plate numbers across states. The server does not verify vehicle ownership. The broker receives IDs and claim tokens only. External alerts require the configuration below.

DC monitoring requires `CAPSOLVER_API_KEY` on the checks worker. Set it in the ignored root `.env` or deployment environment and recreate the services. Compose passes the key only to that worker. Keep it out of source control, container builds and client apps.

DC searches by plate **and registration state**. The checks worker keeps the DMV session while fetching the image, calls CapSolver's synchronous [ImageToTextTask API](https://docs.capsolver.com/en/guide/recognition/ImageToTextTask/), then submits only the search form. CapSolver receives the CAPTCHA image and API key; it does not receive plates, DMV cookies or ticket details. Each check makes at most two paid solves, retrying only an explicit rejected-CAPTCHA response. Solver failures, unexpected pages, identity mismatches and inconsistent totals leave the previous successful check and tickets intact and use the normal worker backoff.

The DC portal lists tickets currently due, rather than a complete paid-ticket history. Disappearing tickets remain in the account with their last observed details; absence does not establish payment or dismissal. Dates are stored as `issued_on`, with `issued_at=null` and `time_source=date_only`. The displayed amount is the current balance, not an inferred original fine. Settings → Ticket monitoring lets a signed-in driver enroll a DC plate directly with explicit consent. Direct on-device garage checks remain Syracuse-specific.

## Email and mobile push

Add credentials in `.env` or the protected deployment environment. Compose gives the API and other producers a read-only list of configured channels. Only the delivery worker receives the SMTP and signing secrets. Keep `SECRET_KEY` stable across services and avoid logging rendered Compose configuration.

| Channel | Delivery worker settings |
| --- | --- |
| Brevo | BREVO_SMTP_LOGIN and BREVO_SMTP_KEY. Use an SMTP key for smtp-relay.brevo.com on 587 with STARTTLS. Sender is CurbWatch <notifications@curbwatch.io>. |
| Apple | APNS_TEAM_ID, APNS_KEY_ID, APNS_PRIVATE_KEY (complete .p8 PEM with newlines or literal \n), APNS_BUNDLE_ID (default com.curbwatch.app), APNS_SANDBOX (default true for development, false for TestFlight and production). |
| Android (Firebase Cloud Messaging) | FCM_SERVICE_ACCOUNT_JSON as one JSON string for a service account authorized to send FCM HTTP v1 messages. |

Use separate development and production deployments and tokens. The delivery worker checks required settings at startup. Recreate services when updating credentials. Test signup, email verification, login, password reset, device registration, a synthetic ticket change and logout with a controlled mailbox and development device before launch. Verify acceptance in Brevo and on the device.

Migration `0025_email_verification` leaves existing addresses unverified and preserves sessions. It sends no bulk email. Returning users can [request and confirm a code](API.md#email-verification) while signed in. Verification uses the existing Brevo delivery worker and scheduler. If mail delivery is unavailable, requests for either kind of code return 503.

Apply migration `0030_signup_challenges_and_weekly_street_facts` and update the API, scheduler and delivery worker before releasing clients that request six-digit codes. The migration preserves existing accounts, sessions and eight-digit challenges. Clients that send no signup code still sign in immediately with an unverified address and receive the usual eight-digit verification email when mail delivery is configured.

New clients request a six-digit code before creating an account. The code lasts 15 minutes, allows five attempts and can be replaced after one minute. The worker clears the encrypted destination after handoff. A successful signup consumes the code and marks that address verified. A supplied but invalid code never creates an account.

For signed-in accounts with unverified addresses, the worker derives the eight-digit code from a random nonce and the shared secret. The database and broker never receive the plaintext code. The code lasts 15 minutes, allows five wrong guesses and belongs to the original account and email address. Replacing or consuming it removes its pending deliveries. The scheduler cleans up expired codes.

Signup, login, password reset and successful password change generate email when SMTP is configured. The first plate check establishes a baseline. New tickets and status changes after that go to the configured email address and active registered devices. External alerts omit plate numbers, locations and amounts. The durable outbox retries failures independently up to six attempts. A crash after provider acceptance can result in a duplicate.

### Apple push on Apollo Labs

1. Deploy the API, checks worker, delivery worker and scheduler together. Use `APNS_SANDBOX=false` on all four for TestFlight and the App Store. The API and worker must agree on the [Apple push environment](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns). Keep development tokens on a separate sandbox deployment.
2. On the delivery worker only, set `DELIVERY_WORKER=true`, `APNS_TEAM_ID=YB7696R3VF` and `APNS_BUNDLE_ID=com.curbwatch.app` for the current CurbWatch signing team. Use the secret store for `APNS_KEY_ID` and `APNS_PRIVATE_KEY` from a production APNs signing key authorized for this bundle. An App Store Connect upload key serves a different purpose. Keep the private key out of the app, source control and logs.
3. Restart the services with the updated environment. Verify [cities](https://api.curbwatch.io/api/v1/cities/) reports `ticket_checks: true` for each supported city. Confirm the checks worker has the required provider credentials. Check that the scheduler dispatches checks and deliveries and both workers consume their queues.
4. Use the updated TestFlight app on a physical iPhone. Sign in, turn on **Push alerts for monitored vehicles** in Settings, allow notifications and tap **Send test push**. Look for **CurbWatch test alert** on that phone. In Django admin, a `push_test` delivery marked `sent` means APNs accepted the request. Confirm actual receipt separately. A pending delivery with zero attempts suggests the scheduler or delivery worker needs attention.
5. Enroll an authorized vehicle and verify its first successful check. Existing tickets form the baseline. Verify a later new ticket or status change reaches the phone and opens Vehicles. For a repeatable check without live plate data, run the delivery tests against the isolated test database.

## Boulder and Colorado Springs

Normal setup imports `us-co-boulder` and `us-co-colorado-springs`. The [v4 maps](API.md#public-activity) contain 3,940 and 20,609 addressed segments respectively. Try downtown Boulder (40.017, −105.279) and Colorado Springs (38.834, −104.823). These are static street maps in Mountain time. There is no block-level citation history, sweeping schedule or recurring plate monitoring for either city.

The [generator](seeds/colorado.py) clips named local and secondary roads with numeric addresses to the incorporated city limits in 2026 Census TIGER/Line. It uses the Census TLID for a stable block key. To reproduce the seeds, download the three ZIP archives named in the script and run `uv run backend/seeds/colorado.py /path/to/zips` from the repository root. The coverage dates represent the map release. The address ranges describe the source edges and may extend beyond a clipped segment.

## Fort Collins, Colorado

In **Ticket monitoring**, choose a registration and **Check Fort Collins once**. Each confirmation submits the state and plate to the [city’s citation form](https://fcgov.t2hosted.com/Account/Portal). The app recognizes the portal’s message when it finds no matching vehicle. Recent citations can take until the next business day to appear. To add ticket details, verify a matching result with an authorized, redacted sample first. The check leaves ticket history and recurring schedules unchanged.

## Denver, Colorado

Normal setup installs `us-co-denver` from `seeds/denver.json.gz`. The map uses Mountain time. Each constructed, addressed Denver street segment uses its municipal `MASTERID` for a stable key. The [city sources](../THIRD_PARTY_NOTICES.md) supply night sweeping indicators and area schedules joined by `SSSID`. A missing schedule gives no assurance about parking. Check posted signs and [Denver’s address lookup](https://denvergov.org/Online-Services-Hub/Street-Sweeping-Schedules) for side-specific restrictions.

The [v3 snapshot](API.md#public-activity) keeps annual citation counts by type at city level. There are no individual Denver tickets in the public archive, block risk estimates or recurring Colorado plate checks.

~~~sh
docker compose exec imports python manage.py audit_denver
docker compose exec imports python manage.py sync_city us-co-denver
~~~

The audit validates the municipal downloads without touching the database. To regenerate the seed, add `--write-seed /tmp/denver.json.gz` to the audit and copy the file from the imports container into `backend/seeds/`. Use `sync_city us-co-denver --full` to refresh unchanged releases. If a release changes during download, goes backwards or loses more than 10% of streets or scheduled segments, the previous map stays available.

## Montgomery County, Maryland

The countywide archive and the downtown Bethesda map share the code `us-md-montgomery-county`. The annual DOT file omits AM/PM. The [v2 snapshot](API.md) shows historical weekday counts and leaves hourly activity unavailable. See the [coverage audit](../docs/maryland-plan.md) for the match method, excluded facilities and expansion candidates.

~~~sh
docker compose exec imports python manage.py audit_montgomery
docker compose exec imports python manage.py sync_city us-md-montgomery-county
~~~

The audit downloads and validates the public feeds without writing to the database. To regenerate the bundled map, run the audit with `--write-seed /tmp/montgomery-county.json.gz` and copy the file to `backend/seeds/`. The sync checks for a completed July–June release with records in every month, unique ticket numbers, stable daily counts and unchanged metadata. The map requires at least 70% coverage of eligible Bethesda addresses. A failed refresh leaves the last published data intact. Use `--full` to force reconciliation even when release timestamps are unchanged. The first sync can only recover the fiscal year still available at the source.

The [county parking portal](https://wmq.etimspayments.com/pbw/include/montgomery/input.jsp) receives the plate and state for an authorized registration. Checks run about hourly. New garage saves and existing eligible registrations include the county. The first successful check establishes a baseline. The county warns that tickets may take seven days to appear. An explicit zero balance or “Plate is not found” leaves previous ticket details intact. For both Montgomery County and DC, an empty response must match the agency and submitted plate. The state selector may reset to the agency default only on these explicit empty results. The developer API keeps the completeness flag false.

**Positive results still require live verification.** The checker accepts the observed zero-balance response and provisionally supports the DC-style eTIMS ticket table. A positive result requires a matching registration, unique ticket numbers and reconciled amounts. DC adjudication colors have no assigned county meaning. An unfamiliar layout triggers a retry. Only the search form is submitted.

The worker saves all verified rows from the initial county response in batches of 500. Repeated results update history by ticket number. A partial range or multiple-page indicator stops the import and preserves the previous check while the county paging format awaits verification. The account API serves 50 saved tickets per page. The [county integration test](core/tests/test_montgomery.py) exercises 1,001 synthetic tickets across 21 account pages, including a repeat and an incomplete response.

With `SENTRY_DSN` configured, include `MONTGOMERY_TICKET_PARSE_SUCCESS` (info), `MONTGOMERY_TICKET_PARSE_FAILED` and `MONTGOMERY_UNEXPECTED_RESPONSE` (error) in the team’s Sentry alert rules. Use [Ticket parser verification](#ticket-parser-verification) to locate the first matching case locally within 24 hours. A registration alone generates no signal.

## Additional Maryland ticket monitoring

The init container runs `python manage.py install_ticket_agencies` after migrations. It registers Baltimore and all seven authorized Passport agencies without contacting any provider. The seven Passport agencies use bundled 2026 Census TIGER/Line geometry (see `seeds/maryland.py`). Streets appear in gray with no activity estimates. They have no verified public citation archive, so import and recompute actions skip them. No existing garage plate is automatically added to these issuers. Each subscription requires separate authorization in Ticket monitoring.

[Baltimore City Finance](https://services1.arcgis.com/UWYHeuuJISiGmgXx/arcgis/rest/services/Finance_Parking_Fines/FeatureServer/0) includes parking, traffic and automated enforcement. The connector filters supported parking codes on the server, uses an exact registration match and verifies the returned count and page order before saving. A successful hourly check reflects the published dataset. Upload delays and redactions are possible. Verify the balance on the [city portal](https://pay.baltimorecity.gov/parkingfines/).

### Baltimore City public archive

The import worker populates `us-md-baltimore-city` on its first nightly run. **Run full import** or `python manage.py sync_city us-md-baltimore-city --full` reconciles all available parking history in 90-day batches. Each batch verifies the source revision, count and ordered record IDs before committing. A retry resumes from the last committed date. New releases cover new dates, the partial day, the status window, older months with changed counts and undated records. Use a full import for older corrections. The public archive omits vehicle and payment fields. Source disappearance does not establish payment.

The Finance table mixes parking and moving violations. Both connectors use the same parking codes. The timestamp in this table represents local wall time encoded as UTC milliseconds. A comparison with 838 matching meter citations in the [2026 annual layer](https://services1.arcgis.com/UWYHeuuJISiGmgXx/arcgis/rest/services/Parking_and_Moving_Citation_2026/FeatureServer/0) confirmed the local clock against `ViolDateEST` in July and December.

The map covers 52 weeks ending the day before the latest issue date. It groups active [city centerlines](https://baltegis.baltimorecity.gov/mapping/rest/services/Address_Points/Street_Centerline_Native/FeatureServer/0) by street and hundred block. The matcher normalizes street types, unit blocks and common name abbreviations such as St. Paul and Mt. Royal. A centerline spanning several hundreds can receive tickets from its published left and right address ranges. A missing direction or street type must resolve to a single street. Where segments overlap on that street, the labeled hundred takes priority. A change in matching rules rebuilds the 52-week map from saved citations on the next sync, even when Finance has no new release. Undated records, lots and unresolved addresses stay in the archive. Publication requires records in every week and at least half of the dated window to match a block. The city summary reports unmapped records under `history.window_unmapped`. The existing map remains available during the import. Baltimore monitoring still requires separate driver consent.

See the [Maryland source review](../docs/maryland-plan.md#public-citation-archives) for the other issuers.

### Passport RMC

[Passport’s terms](https://www.passportinc.com/policies/terms-of-use/) restrict automated extraction. Recurring access requires agency authorization. The [issuer registry](core/providers/ticket_agencies.py) fixes each HTTPS origin. The connector verifies the operator against the captured ID where available, resolves the state on that tenant, and sends the enrolled plate only to that origin. It never reuses browser cookies.

The supplied captures show only a specific no-match envelope inside HTTP 200. Operator and state discovery need validation against an approved session. The positive parser is provisional. Its synthetic tests require matching registration and operator, an independent count, unique numbers, dates and explicit cent amounts. An unfamiliar positive, partial list, redirect or ambiguous empty response fails the check. History and last success are preserved. Do not infer payment from a missing record.

For the first positive or a changed format, check the count-only parser signals and the 24-hour staff review filter. A local candidate requires a matching registration. Obtain the driver’s permission before comparing results, retain only redacted test fixtures and adjust the parser version after a change. Never commit HAR files, cookies or identifying ticket data.

## Buffalo

Compose installs the [public map](seeds/buffalo.json.gz) without network access and preserves newer data on upgrade. Try Nearby streets at 42.890, −78.874. Each map uses the most recent consecutive weeks with usable coordinates, up to 52, through a closed month in Eastern time. The city does not publish plates, balances or dispositions in this feed.

~~~sh
docker compose exec imports python manage.py audit_buffalo
docker compose exec imports python manage.py sync_city us-ny-buffalo
~~~

The audit reads the latest 52 weeks of municipal data without database writes. The full sync needs storage for over three million records and their indexes. It reports daily, weekly and district counts as pairs of rows and placements. To regenerate the seed in a development environment, run the audit with the option **--write-seed seeds/buffalo.json.gz** from the backend directory. A failed download, missing day or failed placement check leaves the previous map live. See the [Buffalo integration notes](../docs/buffalo-plan.md) for coverage limits and validation.

**Buffalo plate checks run by default** with the existing global monitoring setting. New garage saves and existing eligible registrations include Buffalo. The worker opens a fresh [PayIt guest session](https://buffalo-ny-payments.mobilgov.com/form/parking) over HTTPS, then submits the plate and state to the saved GraphQL query. It needs no browser, stored credentials or session refresh job.

A live sign-in and plate query returned a verified empty result. Citation fields still need a real positive example. An unfamiliar matching positive triggers `BUFFALO_TICKET_PARSE_FAILED` with counts, preserves the last successful check and is eligible for the [staff review filter](#ticket-parser-verification) when backend Sentry reporting is configured. The [integration notes](../docs/buffalo-plan.md#plate-lookup-and-automatic-ticket-alerts) describe the provider access request and testing limits.

## Washington, DC

The backend includes DC by default. For an existing installation, the usual `docker compose up --build -d --wait` adds the map automatically. The seed contains only block aggregates and street geometry. The iPhone uses it through Nearby Streets.

For an optional manual check, run `audit_dc` to verify the latest 13 published months without changing the database. Use `sync_city` to populate or refresh the archive immediately. The audit can reuse cached ticket files. A sync fetches fresh copies of the selected months.

```sh
docker compose exec imports python manage.py audit_dc
docker compose exec imports python manage.py sync_city us-dc-washington
```

To update the bundled file for a future build, run `docker compose exec imports python manage.py audit_dc --write-seed /tmp/washington-dc.json.gz`, review the audit, then copy it with `docker compose cp imports:/tmp/washington-dc.json.gz backend/seeds/washington-dc.json.gz`. Existing installations keep their own refreshed data.

Check `GET /api/v1/cities/` for `us-dc-washington`, the actual coverage dates and the `ticket_checks` capability. See [Private ticket checks](#private-ticket-checks) for the DC worker requirements. Test `POST /api/v1/streets/nearby/` with `{"latitude":38.898,"longitude":-77.026}`. Nearby uses distance to streets, so results can include DC blocks across a jurisdiction boundary. The map includes 52 weeks through the last accepted month in Eastern time.

DC validates the membership, content, counts and local issue dates of each selected monthly table. The imports container caches compressed layers under `~/.cache/curbwatch-dc` (override with `DC_CACHE_DIR`). Street data expires after one day. Recreating the container clears its local cache and leaves the archive intact.

Budget for all published years, temporary files and PostgreSQL write-ahead logs. The map audit measures only a recent window. See the [DC audit](../docs/washington-dc-plan.md#pilot-audit) for measured storage, coverage and matching limits. If validation fails, the prior map stays live. Inspect the imports log and rerun the audit before retrying. To pause DC alone, set that city's `next_check` to a future time and clear its lease. Resume with the same sync command. Keep city records in place to preserve saved parking.

## Adding a city

Start with a trusted, aggregate-only JSON file following the [synthetic example](examples/us-ca-example.json). For a local development stack, the example can be loaded without a rebuild.

~~~sh
docker compose run --rm --no-deps -v "$PWD/backend/examples:/input:ro" api python manage.py import_city us-ca-example /input/us-ca-example.json
~~~

1. Use a stable code like `us-ca-example`, the corresponding two-letter suffix in the city name, an IANA time zone, attribution, inclusive coverage dates spanning 1–52 whole weeks and an offset-aware generation time. Check that the source actually covers all those dates.
2. Include street names, block numbers, cross streets and flattened longitude/latitude line strings in WGS84. Each street name and number pair must be unique within a city. Omit ticket fields on unobserved blocks. Use category index/count pairs. Counts missing from a truncated source are reported as uncategorized.
3. For each hour with activity, encode [slot, mask]. Monday midnight is slot 0, Sunday 23:00 is 167. Bit zero is that weekday's latest date on or before coverageEnd. Set a bit once for any number of tickets in that hour on that date. Keep full counts separately in tickets.
4. Run import_city with the new code and file. The importer validates and swaps the city's blocks and snapshot in a transaction. It refuses older coverage. Saved parking uses an independent key and survives replacement.
5. For automatic refresh, add a module under [core/providers](core/providers/) and register it by code in IMPORTERS. Implement fetch_streets(), fetch_tickets() for the complete public feed, identify(feature) returning a stable ticket number, local issue date and outcome, and build(streets, features, start, end) returning the v1 map. Set WEEKS for the map window. See the Syracuse adapter for source revision and page checks. Register an optional plate checker independently in CHECKERS. Add synthetic tests for parsing, time conversion, source completeness and failure behavior. Rebuild after code changes.

## Development

Run `sh backend/test.sh` with .env present. It builds a random isolated Compose project, checks migrations and OpenAPI, verifies all 13 monitoring jurisdictions and the seeded maps, runs Django tests on a temporary database and removes the test project's volumes. Its test override uses the database administrator only to provision the disposable test database. Never use the test override to serve the API. The test stack omits Beat to avoid contacting municipal servers. Plate searches use synthetic fixtures.

Python dependencies are locked in requirements.txt. Change requirements.in and run the uv compile command in the lockfile header to refresh it. Lint and format with `ruff check backend` and `ruff format --check backend`. Keep Rust optional until profiling identifies a CPU bottleneck.

## Sentry monitoring

Set `SENTRY_DSN` to the **curbwatch-backend** client key in the ignored root `.env`
or inject it through the server environment. Leave it empty to disable reporting.
Compose passes it to Django, workers and Beat. The isolated test script disables reporting.

Local runs default to **development**. Only set `SENTRY_ENVIRONMENT=production` in
the deployment environment. Set `SENTRY_RELEASE` there to the deployed version,
for example `curbwatch-backend@<git-sha>`. Recreate the services after changing these values.
Keep the backend DSN separate from mobile and never put an upload token in the app containers.

Sentry captures unhandled errors, traces, profiles during traces, warning and error logs
from worker code, HTTP response counts by status and job counts by task and outcome.
Development samples all traces and profiling sessions. Production samples 10% of each.
Request bodies, headers, cookies, query parameters, local variables and task arguments
are excluded. Production exception messages are filtered. Keep personal data out of logs.

Production Beat check-ins create monitors for `dispatch` and `archive-partitions`
when scheduled. The five-second `deliver` job uses worker metrics and traces because
Sentry Crons requires whole minutes. Set up uptime checks separately after deployment.

### Ticket parser verification

The [ticket diagnostics helper](core/providers/ticket_diagnostics.py) observes existing checks.
It never starts a lookup. Filter **curbwatch-backend** by environment and the `signal` tag.
The active parsers use `BUFFALO`, `MONTGOMERY`, `DC` and `NYC`.
Only production events are candidates for live verification.

| Example signal | Meaning and response |
| --- | --- |
| `BUFFALO_TICKET_PARSE_SUCCESS` | The first complete Buffalo result with tickets produces an error-level event for manual review. Check `BUFFALO_TICKET_PARSE_FAILED` for unrecognized citation fields. |
| `DC_TICKET_PARSE_SUCCESS` | The parser accepted a complete result with parking tickets. Compare the fields with an authorized sample. This info event does not verify delivery to a phone or mailbox. |
| `NYC_TICKET_PARSE_FAILED` | The source reported rows and validation failed. Check the `stage` tag for the failed step. Even when all rows decoded, the totals or release may have changed. |
| `DC_UNEXPECTED_RESPONSE` | The response established neither a valid ticket count nor a verified empty result. Inspect the provider format with a controlled example. |
| `NYC_UNKNOWN_VIOLATION` | Review the parking classification rules. Recognized parking rows are kept. If there are only unclassified rows and possible camera violations, the worker retries and preserves the prior successful check. |

`returned` is the source count when available, `parsed` counts decoded parking rows before
final validation, and `unknown` counts unclassified NYC rows. Confirmed empty lookups and
camera-only results are silent. A failed check preserves ticket history and sends no driver alert.
The event excludes registrations, account and vehicle IDs, ticket details, URLs and page contents.

For supported cities, staff with both vehicle and ticket view permissions can open **Monitored vehicles →
Ticket parser review (24 hours)**. The filter keeps the first matching candidate for each signal
in the local cache using the vehicle ID and enrollment timestamp. A mismatch, expired cache entry,
removed or replaced registration, or inactive account cannot identify a candidate for that check.
Get the driver's permission before testing. Reproduce the relevant layout with fictional values
in a regression test. Keep the original response and real identifiers out of code and Sentry.

Colorado uses the same staff permissions and review filter. After a new Colorado plate registration
commits, `CO_PLATE_ADDED` reports the addition once across all city monitors. An unverified Fort Collins response can also raise
`FORTCOLLINS_LOOKUP_REVIEW` for a registration from any state, at most once per hour while the cache is available.
Neither warning contains vehicle or account details. The filter retains the latest local reference for up to 24 hours.
Ask the driver for permission before testing with a real plate.

For recurring parsers, the shared cache limits each problem to one event per hour per environment, city, parser version
and stage. The first successful parse has no expiry, though cache eviction or restart can rearm it.
After live verification, remove that city from `AWAITING_VERIFICATION` to retire its first-success
event and review filter. Failure reporting continues. Increment `PARSER_VERSION` for a
city when a revised parser needs a fresh sample.
