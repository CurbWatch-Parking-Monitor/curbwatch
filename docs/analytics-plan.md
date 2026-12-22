# CurbWatch analytics backend

**v1 · Django, PostgreSQL and Celery.** The [staff Scalar catalog](https://admin.curbwatch.io/admin/api-docs/analytics/) documents 21 backend events and 25 client observations. The apps emit client observations through the authenticated [ingestion routes](../backend/API.md). Migration 0022 adds the subject and event tables. Migration 0023 adds the report permission and an occurrence-time index. The existing dispatcher prunes expired records. The [admin analytics page](../backend/README.md#event-analytics) reports directly on retained client events and account registration dates. Internal producers, aggregate tables and reporting jobs remain planned work.

| For | Start here |
| --- | --- |
| Admin redesign | [Example report with synthetic data](analytics/report-v1.example.json) and the report contract below |
| iOS and web | [JSON Schema for all 25 client events](analytics/events-v1.schema.json), request example and event definitions |
| Backend | [Ingestion](#ingestion), [trusted outcomes](#trusted-outcomes), [storage and jobs](#storage-and-jobs) and [delivery plan](#delivery-plan) |

Use one collection service with two authenticated routes. Save the validated, sanitized event in PostgreSQL before acknowledging it. Compute summaries asynchronously. Clients describe actions they observed. Django and workers own facts such as enrollment, successful checks and new tickets. A client can never add a ticket detection to the numbers by submitting an event.

## What the apps can skip

The [catalog generator](../backend/core/analytics_catalog.py) publishes the same inventory in the private OpenAPI download under `x-curbwatch-analytics`. Its `client` entries come directly from the schema. Its `backend` entries identify the producer and whether it can use a retained record, must capture a transition or needs only an aggregate counter. The four changes from the initial draft are below. None of these four names are valid in client JSON.

| Backend event | How to derive it | What only the app knows |
| --- | --- | --- |
| `parking_started` | One new consented [Stay](../backend/core/private.py) per account and client ID. Use the original start, including an offline upload. A restart creates a new stay. | `parking_choice` supplies comparison, level and start vs. restart for the session funnel. Never add this to the number of synced stays. |
| `parking_extended` | Compare previous and committed hours for an existing active stay. [Web sync](../web/src/store.ts) sends `extend: true` even on creation or retry. Count only a strict increase. | Multiple offline edits can collapse into one write. Only send `reminder_follow_up` for a qualifying response to an opened reminder. |
| `departure_reported` | Count the first non-null departure, including a first upload with both start and departure. Compute elapsed and planned buckets server-side. | The app can attribute a response to a locally opened reminder. Timer expiry is never a departure. |
| `enrollment_failed` | Classify failed vehicle or garage POSTs once per request, including throttled requests. Limit categories to validation, capacity, rate limit, provider availability and other. | Failures before the request reaches Django belong to local operation diagnostics. Never echo the rejected input. |

Use the same division elsewhere. A server response does not show whether a screen was viewed, especially with cached data. Count Web Push scheduling from committed schedule changes, inbox reads from first read timestamps and push registrations from state changes. Keep client-only prompts, visible reminders, alert taps and foreground sessions independent. Never treat a login as a session start or a background task as a human action.

## Admin handoff

The [report service](../backend/core/analytics_reports.py) supplies [CurbWatchAdminSite](../backend/core/admin_site.py) with a permission-checked, JSON-serializable subset of the [example report](analytics/report-v1.example.json).

```python
from core.analytics_reports import summary

report = summary(staff=request.user, days=days, now=now)
```

The `analytics` context contains `active_1d`, `active_7d`, `active_30d`, `active_by_surface`, `activity_by_city`, the parking funnel and `events_by_name`. Each event row includes its schema key, distinct accounts in `value` and occurrences in `events`. The live query uses request time for both `as_of` and `through`, excluding later receipts and future occurrence times. The selected period has `totals` for new accounts, distinct active accounts, session starts and client events. The aligned `daily` rows count signups by registration date and session starts and events by occurrence date. Days before `coverage_from` have no usage history. Overlapping windows use available history and are marked partial. The existing `activity` chart separately counts stays and inbox rows. No report data comes from the example fixture. The broader contract below includes future metrics.

- Accept only 7, 14 or 30 days, default 14. Require active staff with `core.view_analyticsreport` on a new report model. Also check the source model view permissions before any query, following the existing admin. Missing overall access raises `PermissionDenied`. Omit an entire series, breakdown or funnel lacking any required permission. Never reveal hidden totals in another calculation. Avoid caching rendered results across staff.
- `as_of` is request time. `through` is the last completed aggregation watermark. `dates` runs oldest first through today UTC. Include an aligned value and state for each date. The reporting period sets chart width. A 7-day chart still needs 30 days of history for each MAU point.
- Units are named counts or `ratio` in [0, 1]. A measured zero is `0`. Use `ok` for a complete window and `partial` for a measured current day. Use `null` with `pending` for an unfinished cohort, `unavailable` for missing coverage. Dates from `provisional_from` onward may change with offline uploads. Show freshness even when a worker is late.
- A ratio at date D describes the cohort starting D minus `cohort_offset_days` (default 0). For example, a December 15 D30 result concerns November 15 signups. Publish it after December 15 closes. Never treat unfinished cohorts as churn.
- `breakdowns` count distinct accounts per category over the selected window. An account may appear on multiple surfaces. Exclude undisclosed cities. `funnels` return ordered step counts and inclusive cohort dates. Never infer missing keys as zero.

### Initial metric dictionary

All account counts are distinct eligible accounts. Exclude staff, test traffic, synthetic demo actions and developer automation from consumer usage. “Active” means an observed foreground session start or deliberate action such as checking activity, starting parking, opening Vehicles, viewing history or opening an alert. Exclude automatic sync, network retries, notification scheduling, jobs and mere token validity.

| Series or breakdown | Calculation | Additional view permissions |
| --- | --- | --- |
| `active_1d`, `active_7d`, `active_30d` | Active on D or in the trailing 7 or 30 UTC dates ending D, respectively. Union accounts across devices. | User |
| `value_7d` | Union of accounts that viewed block activity, started or extended a stay, or had a successful scheduled lookup in the trailing 7 dates. Include an empty successful result. Track the monitoring-only subset separately. | User, Stay, Vehicle |
| `parking_starts` | Count `parking_started` once per synced stay on its original start date. Exclude local-only stays. | Stay |
| `view_to_park` | Sessions whose first observed activity view on D was followed by `parking_choice` in the same session within 30 minutes, divided by sessions with their first view on D. Include default selections. Wait until every window has closed. | User, Stay |
| `monitored_registrations` | Daily snapshot of distinct account, normalized plate and state combinations across cities. Only the aggregate leaves the operational query. | Vehicle |
| `tickets_detected` | Sum new ticket rows discovered by successful scheduled checks after each enrollment's baseline. Unit is account-enrollment detections. Shared plates can produce multiple detections. | Ticket, Vehicle |
| `inbox_read_24h` | Eligible ticket inbox rows first marked read within 24 hours divided by all eligible rows created on D−1. Exclude initial history. | Notification, Ticket, Vehicle |
| `activation_7d` | Share of D−6 signups with a parking start or first registration enrollment on days 0–6. | User, Stay, Vehicle |
| `retention_d1`, `retention_d7`, `retention_d30` | Fraction of the signup cohort active on that exact later UTC date. Include eligible signups with no observed return in the denominator. | User |
| `active_by_surface`, `activity_by_city` | Active accounts by iOS, browser or installed PWA. City counts require an explicit activity view in the selected city. | User, plus City for city counts |

Keep source permissions in a fixed metric registry. Each entry declares its key, source, unit, dimensions, window, numerator and denominator where applicable, permissions and first reliable date. Return unavailable for a zero denominator. The fixture shows a representative subset.

### Ordered journeys

- **Parking** · Count each analytics session once. Require `session_started → street_selected → activity_viewed → parking_choice` in sequence within 30 minutes of opening. Include sessions started on complete dates in the selected range once their window has closed. Show duration selection, reminders, extensions and departures separately because a driver may use the default duration or decline reminders. The last step divided by the viewed step measures conversion for that path. Also compute a broader ratio for any session with a view followed by a start, including default map selections. Require User and Stay access.
- **Monitoring** · One account per signup cohort. Follow signup → Vehicles opened → add started → registration entered → server enrollment → first successful baseline → later history visit in a new session. Use days 0–6 for the full path. End the cohort range seven dates before today and include the chosen number of signup dates. Require User, Vehicle and Ticket access. A driver may go directly to monitoring through Settings, so report overall enrollment separately.
- Order client steps by session sequence, allowing gaps. Compare cross-session steps by UTC occurrence minute. Use causal order for same-minute confirmed transitions such as signup before first use. Leave ambiguous sequences out of ordered conversion. Recompute after late arrivals. Counts at successive steps must never increase.

## Ingestion

| POST route | Required context |
| --- | --- |
| `/api/v1/analytics/events/` | Existing [native bearer session](../backend/core/auth.py). Accept `ios` in v1. |
| `/api/v1/web/analytics/events/` | Same-origin [web.Private](../backend/core/web.py) with cookie, CSRF and a **required**, matching `X-CurbWatch-Owner`, as in [BrowserFriends](../backend/core/friends/views.py). Reject Authorization headers. Accept `web` or `pwa`. |

Both use HTTPS, JSON, trailing slashes and `Cache-Control: private, no-store` on every response. The server derives the account and transport. PWA mode is a client observation. Never accept admin sessions, API keys, MCP grants, an account field or a client claim of authorization as analytics credentials. Both routes are registered in [config/urls.py](../backend/config/urls.py). The [web proxy](../web/nginx.conf) already forwards this namespace.

### A single event

```json
{
  "event_id": "03186f2c-8803-4b31-a2c4-d094912b24ca",
  "session_id": "b1a9ce37-ca18-4077-8e33-d817e8c49311",
  "sequence": 4,
  "occurred_at": "2026-12-15T14:32:00Z",
  "surface": "ios",
  "event_name": "activity_viewed",
  "event_version": 1,
  "event_data": {
    "city": "us-ny-syracuse",
    "level": "moderate",
    "source": "bundled"
  }
}
```

For offline flushes send `{"events": [ ... ]}` containing 1–25 complete events from the same account and surface. Multiple sessions are allowed. A single event follows the same path as a one-element batch. Use fresh, lowercase random UUIDv4 values for event and analytics session IDs. Never reuse an authentication session or an operational record ID. Increment sequence from 1 within a session. Rotate after 30 minutes of inactivity, four hours, account change or sign-out. Retain IDs, sequence and occurrence time on retry.

### Validate, project, commit

1. **Bound the input.** Cap the uncompressed body at 32 KiB at the proxy and in a dedicated DRF parser, including streamed bodies. Reject content encodings, non-JSON media, invalid UTF-8, duplicate keys at any depth, excessive nesting (maximum six containers), floats, non-finite values and oversized integers before schema validation. Cap each compact event at 2 KiB. Accept only objects. No query parameters. Use a dedicated budget of 30 requests/minute and 300 events/minute per account shared across both routes. Use the existing Redis cache with expiring atomic counters, count failed attempts and leave the parking and vehicle quotas alone.
2. **Validate the closed schema.** Use the [draft 2020-12 schema](analytics/events-v1.schema.json) packaged with the API as the source of truth. Declare `jsonschema` directly in [requirements.in](../backend/requirements.in) for ingestion. Compile once, index branches by `(event_name, event_version)` and run all envelope and cross-field rules. Reject extra fields at every level, wrong types including booleans for integers, nulls, unknown names and unsupported versions. Never coerce or silently drop input keys. Test optimized dispatch against the full schema. Version incompatible changes separately so older clients remain valid.
3. **Validate meaning.** Parse the UTC minute with a calendar-aware parser and round-trip exactly. The local validator has no date-time format checker installed. Accept new events from the last seven days through five minutes ahead of receipt, within the eligible account period. Hold future minutes out of reports until reached. Enforce route/surface, native/browser metadata, web-only worker and install events, and channel compatibility. Validate any identified city against the supported city catalog. Apply the consent rules below.
4. **Sanitize by construction.** Build a new typed record from the allowlisted fields of the matching schema. Normalize verified timestamps and identifiers, map unknown releases to `unknown`, bucket device versions for reports and store only permitted categorical data and bounded measurements. Never persist `request.data`, a raw request copy, unknown field names, arbitrary tags or error messages. No payloads in Celery, logs, Sentry, metrics dimensions, validation errors or failed-event queues. [Backend monitoring](../backend/config/monitoring.py) already excludes request bodies. Test this for failures too.
5. **Commit atomically.** Reject repeated event IDs or sequence slots within a batch. In a short transaction lock the account's analytics subject, compare existing keys, insert only new rows and mark affected UTC dates dirty. Enforce uniqueness in PostgreSQL. An identical retry is a successful duplicate, including after a lost response. Reusing an ID with changed canonical content or a sequence slot with another ID is a conflict. Compare existing events before applying the new-event age limit, while still enforcing current authorization. An error at any index writes nothing. Acknowledge only after commit. No broker dependency on this path.

| Response | Client behavior |
| --- | --- |
| `200 {"accepted":1,"duplicates":0}` | Remove the whole batch. A replay can return `{"accepted":0,"duplicates":1}`. |
| `400 {"code":"invalid_event","index":2,"field":"event_data.level"}` | Index is zero-based. Discard the offending event and resubmit the rest. Use only fixed error codes and known schema paths. Omit the field for an unexpected key. For a malformed envelope omit the index. |
| `400` with `invalid_json`, `unsupported_version`, `invalid_time` or `invalid_batch` | Never loop on the unchanged input. Repair or discard. |
| `401` or `403` | Stop sending under that session. Clear ineligible records. Never transfer a queue to another account. |
| `409 event_conflict` | Drop the indexed conflict and retry remaining events with original IDs. |
| `413` or `415` | Split oversized batches. Discard a single oversized event or fix media type. |
| `429`, transient `5xx` or transport failure | Respect `Retry-After`, otherwise use capped exponential backoff with jitter. |

Keep queues local to the signed-in account and bounded to 250 events and seven days. Flush at 10 events, after 30 seconds in the foreground or on reconnect. Prioritize actual actions over performance samples. Never block a user operation. Clear on logout or loss of consent. Validate again before flushing. A delivery failure must never generate another analytics event.

## Client event guide

The schema is exhaustive for field names, enums, ranges and required keys. These rules define when a client should emit an event.

| Events | Trigger and measure |
| --- | --- |
| `session_started`, `session_ended` | First foreground use and observed end. Count sessions, entry source, release, broad device and display class, OS and browser majors (0 when unknown). Use foreground minutes only for observed ends. Report the percentage with a known end. |
| `coverage_checked`, `street_search_completed`, `street_selected` | A deliberate lookup, committed search and final selection. Count unsupported requests separately from network failures, zero matches and GPS vs. map vs. search. Skip keystrokes, automatic viewport fetches and map redraws. |
| `activity_viewed`, `history_explored`, `duration_selected` | A visible result, committed history interaction and final duration selection. Preserve weekday-only Bethesda and insufficient data as distinct from low activity. Measure bundled or cached use separately from actual offline requests. |
| `parking_choice`, `reminder_follow_up` | On a successful start compare the first rated block to the final choice for the same plan and city. Count distinct alternatives on device and send only categories. Use `high_to_lower` only for a different block. Report a reminder follow-up only for an extension or departure within 30 minutes of opening it. Skip local-only parking. |
| `vehicles_opened`, `vehicle_add_started`, `plate_scan_finished`, `registration_entered` | Count attempts, recognition and manual edits. Compute edits on device. Corrections are a proxy for scanner quality. Send no characters or image data. |
| `refresh_requested`, `ticket_history_viewed`, `ticket_opened`, `portal_opened` | Measure explicit refreshes, history visits, entry channel and delay. A cached history read is distinct from a provider lookup. Older clients may still report `portal_opened`. |
| `permission_result`, `reminder_observed`, `alert_opened`, `preference_changed` | Record observable outcomes only. Use one event per observed phase. Compute delay and whether an action followed an opened reminder or alert within 30 minutes locally. Count explicit prompts separately from eligibility. No background polling of permission state. |
| `operation_finished`, `pwa_installed`, `plan_previewed` | One bucketed timing per user operation, one observed install callback or one plan interaction. Skip analytics requests. Standalone launches can measure PWA use where install signals are unavailable. Previews cannot establish a purchase. |

## Trusted outcomes

Use explicit calls at successful state transitions and aggregate counters for request outcomes. A signal on every model save would count retries, staff corrections and reconciliation updates incorrectly. Use the [backend catalog](../backend/core/analytics_catalog.py) for the internal registry and add strict types, no extra keys and a separate writer unavailable to the HTTP views. Use server time for receipt, the actual business timestamp where known, a private subject reference where eligible and a stable, scoped deduplication key. Declare every internal fact with a version. The following producer rules supplement the catalog.

| Producer | Internal facts and accounting rules |
| --- | --- |
| [accounts.py](../backend/core/accounts.py) | `account_created(transport)` once per committed consumer signup. Transport is native or browser. Increment aggregate counters for submitted, rejected and completed forms without form fields or specific rejection reasons. |
| [private.py](../backend/core/private.py) and [plate_limits.py](../backend/core/plate_limits.py) | `registration_started(origin)` on zero to one city and `registration_stopped()` on one to zero for that account and registration. Origin is garage or single city. `monitoring_alerts_changed(muted)` once per actual registration-level change. Do not copy any abuse counters or plate digests. Snapshot active registrations and accounts with vehicles daily. Derive average registrations per account from these counts. |
| [tasks.py](../backend/core/tasks.py) | `check_finished(city, trigger, outcome, baseline, new_count, changed_count)` once per committed enrollment check. Trigger is scheduled, staff or developer. Outcome is success, failed or skipped. Use bounded nonnegative counts, zero on skips and failures, and the full reconciliation counts, including the bulk path. Capture baseline before changing `last_success`. Exclude historical rows, unchanged NYC releases, repeated claims and staff/developer checks from consumer detection totals where appropriate. Count provider requests separately from the enrollments each request serves. |
| [delivery.py](../backend/core/delivery.py), [webpush.py](../backend/core/webpush.py) | `alert_finished(channel, outcome, attempts)` once per terminal ticket or reminder delivery. Channels are email, native push or web push. Outcomes are provider accepted, cancelled, failed or invalid device. Record the terminal outcome before destructive cleanup. Exclude login, recovery and password mail. Count scheduled reminders separately. |
| [Notification and Stay](../backend/core/models.py) | Use authorized aggregate queries. Record a baseline marker on newly created inbox rows in both reconciliation paths so the 24-hour read metric has a reliable denominator. Unclassified historical rows are ineligible. Count account saves by distinct stays. Compute city-local weekday/hour using the city's time zone. Count reported departures only when `left_at` exists. Never join a raw stay to the clickstream. |
| [friends/service.py](../backend/core/friends/service.py) | Count request creation and first acceptance from actual transitions. For cohort acceptance increment the original request date's aggregate when accepted. No handles, link values, phrases, recipient IDs, social graph or block information. |

For committed facts, insert the small, already projected record in the domain transaction with a short timeout and nested savepoint. A domain rollback must also remove its fact. On an isolated analytics write failure, roll back the savepoint, preserve the primary operation and record a fixed failure counter. Mark affected report coverage incomplete and reconcile from source data where possible. A failed analytics POST itself must return a retryable error on a database outage. No network calls in either transaction.

### Other reports supported by these sources

- Compute surface overlap and return frequency from distinct subject memberships during aggregation. The admin cannot derive overlap from independent surface totals. Classify a new account by signup date. Derive time to first value from signup to first activity view, start or enrollment. Group by month for cohorts. Report only observed periods.
- Calculate detection rate per city as successful non-baseline checks with new tickets divided by all successful non-baseline checks. Record a separate lag bucket only when the provider exposes a trustworthy publication time. An issue date alone cannot measure publication-to-detection time.
- Use provider acceptance per terminal attempt group, inbox read rate, observed opens and local follow-up actions as separate measurements. Multiple devices can receive one notification. Do not divide arbitrary client opens by deliveries or infer email reads, actual push receipt, tickets prevented or payment success.
- Keep [landing demo actions](../landing/monitoring.js) separate from product activity. Count only visitor actions and completed demo paths. Aggregate signup redirects and submissions by date and platform. Use a fixed source category for campaign reports without raw URLs or referrers. Landing visits, redirects and account totals are independent counts. Exact pre-submit abandonment and visitor-to-account attribution need additional pre-auth observation and consent. No unauthenticated event collector or identity stitching in this design. Keep contact and abuse reports outside analytics.
- Leave App Store acquisition, crash-free sessions, hangs, memory, background activity and battery impact to aggregate platform diagnostics or [existing iOS monitoring](../ios/CurbWatch/App/Monitoring.swift) where available. Keep [web errors](../web/src/sentry.ts) and backend traces in their current diagnostics systems. No identifiers to join those systems. Use bucketed client performance data for timing distributions and failure rates. Do not invent unsupported city names from failed location matches. A named expansion ranking would need an explicit city choice. Billing conversion needs confirmed billing outcomes.

## Storage and jobs

The client models live in [core/models.py](../backend/core/models.py). The table below includes future reporting work. No new service, activation setting or rollout control.

| Model | Minimal data and invariants |
| --- | --- |
| `AnalyticsSubject` | Random UUID primary key, restricted one-to-one account relation with cascading deletion, eligible-since and last-seen timestamps. No profile fields. Used only for deduplication, deletion and cross-platform counts. |
| `AnalyticsEvent` | Subject FK, source (client or server), event key, nullable session key and sequence, occurrence minute UTC, server receipt time, transport/surface, name, version, sanitized JSONB data. Generate separate SHA-256 digests over subject UUID, purpose and input UUID for client keys. Never store original IDs. Server keys derive from immutable transition IDs scoped to the subject and fact type, never from a plate. |
| `AnalyticsDay` | Unique UTC date, dirty generation, last processed generation, watermark and source coverage. Use separate rows per source if write contention appears. |
| `AnalyticsCounter` | Aggregate-only inputs such as form submissions and signup redirects. Unique date, source, allowlisted measure and category. Increment atomically. No subject, session or visitor identifiers. Keep these inputs separate from derived reports so a rebuild never adds counts twice. |
| `AnalyticsReport` | Unique date, metric version, metric key, dimension type and fixed bucket. Use explicit total buckets. Store counts, numerator, denominator, distinct contributor count and freshness as appropriate. No subject, session, free text or arbitrary filter columns. Expose through the permission-checked reporting service only. |

- Unique `(subject, source, event_key)` plus conditional unique `(subject, session_key, sequence)` for client events. Require both session columns on client rows and neither on internal rows. Check positive versions and bounded sequence numbers. Index `(name, occurred_at)`, `(subject, occurred_at)` and receipt time for pruning. Start with an ordinary table. Measure before partitioning.
- Register monitored tasks through [core/tasks.py](../backend/core/tasks.py) and [Celery beat](../backend/config/settings.py). Use short, bounded jobs on the existing `imports` worker, separate from checks and delivery. Every 15 minutes rebuild changed dates and affected trailing windows, cohort outcomes and the three supported report periods. Rebuild account unions from distinct subjects, never by adding daily distinct counts. Persist current breakdowns and funnels under fixed period keys. Serve the last completed snapshot while refreshing. Expose stale coverage explicitly.
- For each rebuild capture the dirty generation, use a consistent database snapshot, replace the affected aggregate rows transactionally, and clear only the generation processed. A concurrent write leaves the date dirty. Use a nonblocking job lock, retry safely, and sweep the previous eight dates plus dependent windows nightly. Precompute exact distinct counts before expiry. Never reconstruct old snapshots from today's vehicles. Alert on lag, failed facts, rejected schemas, duplicate rates and pruning backlog using bounded labels.
- Suggested retention is **90 days for sanitized events**, including server facts, and **13 months for aggregate counters and reports**. Prune daily in small indexed batches. Drop inactive subject mappings once their last retained event expires. On deletion or applicable consent withdrawal, remove linked events and mappings, invalidate affected reports and rebuild the recoverable range. Prevent queued older events from reappearing using the account's current eligibility period. Preserve only sufficiently aggregated historical totals beyond the recomputation horizon. Do not change operational record retention.

### Data boundaries

Apply CurbWatch's [privacy disclosures](../landing/privacy/index.html) and existing account, location, parking and monitoring choices. Sign-in, parking consent and camera permission do not establish analytics consent. Document the new processing and retention and determine the applicable consent basis before collecting. Check eligibility both at capture and ingestion. The authenticated server must enforce any required account authorization independently. A client-supplied boolean cannot authorize collection.

- Keep signed-out iPhone use local. Never queue guest activity for later attachment. For local-only parking omit parking events and related reminder follow-ups. Where location sharing is unavailable use `undisclosed` and omit location-derived details that would conflict with the user's choices. The server cannot infer a device-only preference from a bearer token. Report observed eligible activity only and disclose this coverage bias alongside platform comparisons.
- Exclude plates and hashes of plates, photos, exact coordinates, block IDs, search strings, account fields, ticket numbers, balances, officer data, message contents, session credentials, push addresses, IP addresses, full user agents, raw URLs and device fingerprints. Analytics is pseudonymous while the mapping exists. Never reuse product events for enforcement, billing or authentication.
- Show counts even when only one account contributes. Keep these aggregates restricted to staff with the required permissions. Use fixed one-dimensional breakdowns, no arbitrary combinations or drill-through. Keep pre-auth and external aggregates separate from account-level reports. Review [iOS masked replay](../ios/README.md#sentry-monitoring) and disclosures independently. No replay data enters these tables.

## Delivery plan

1. **Contract and privacy.** Finalize the event registry, definitions, eligibility, data inventory and disclosures. Add fixtures for every valid branch and invalid type, field, version, date and origin. Document both transports in [API.md](../backend/API.md) and [staff_docs.py](../backend/core/staff_docs.py), including mandatory browser owner and CSRF headers. Keep developer REST and MCP unchanged.
2. **Database and ingestion.** Add the models, migration, strict parser, projection functions, permissions, throttles and both views. Test real PostgreSQL races, retries, changed payloads, cache headers, malformed JSON, expired sessions, missing CSRF, account switching and all-or-nothing batches. Verify that rejected inputs never reach storage, logs or traces.
3. **Server accounting.** Wire explicit transitions and authorized aggregate queries. Test five-city enrollment as one registration, retries, partial and final stops, muting, baseline imports, changed tickets, shared provider checks, read timing, cancelled alerts and rollback. Backfill only verifiable, permitted aggregate history. Mark all other periods unavailable.
4. **Jobs and reports.** Ship scheduled aggregation and pruning through normal setup and migrations. Test missed runs, concurrent inserts, late arrivals, UTC boundaries, city-local daylight saving changes, exact D1/D7/D30 cohorts, one-account groups, deletion and staff permission combinations. Verify the report shape against the fixture and bound query counts independently of event volume.
5. **Client integration.** Share contract fixtures with the iOS and web owners. Exercise offline retry, account changes, unavailable consent, batch errors and a cross-platform synthetic account. Two devices must yield one active account. A background-only successful check counts toward weekly value and never toward foreground activity. Dashboard rendering belongs to the admin agent.
