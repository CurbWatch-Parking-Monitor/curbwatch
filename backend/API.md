# CurbWatch mobile API

Base path `/api/v1/`. Keep trailing slashes. Use JSON request bodies and HTTPS. List responses contain count, next, previous and results, with up to 50 items per page. Sign in with an active Django staff account to open the [private Scalar reference](https://admin.curbwatch.io/admin/api-docs/) or its [OpenAPI JSON](https://admin.curbwatch.io/admin/api-docs/openapi.json). The reference covers native and browser routes. The admin session grants access to documentation only.

## Analytics events

In the staff Scalar reference, open [Analytics events](https://admin.curbwatch.io/admin/api-docs/analytics/) to browse the v1 names, triggers, client fields and backend sources. The [client JSON Schema](https://admin.curbwatch.io/admin/api-docs/analytics-events-v1.schema.json) defines the strict client payloads. Both OpenAPI downloads include the same machine-readable `x-curbwatch-analytics` catalog. These are staff-only documentation endpoints. The apps submit the 25 client event types through two authenticated endpoints.

| POST route | Credentials and surface |
| --- | --- |
| `/api/v1/analytics/events/` | Native bearer token, `ios` |
| `/api/v1/web/analytics/events/` | Browser session cookie, `X-CSRFToken` and `X-CurbWatch-Owner` with the current numeric account ID, `web` or `pwa` |

Send a single schema-valid JSON object or `{"events":[...]}` with 1–25 events, up to 32 KiB. Send one surface per batch. Keep the same random event and session UUIDs, sequence number and UTC minute for retries. A successful response reports accepted and duplicate counts. Staff activity is excluded. A bad event rejects the entire batch with a zero-based `index`. Drop only that event on a validation error or conflict. Stop on 401 or 403 and back off on 429 or temporary failures. The server accepts new events from the last seven days through five minutes ahead of its clock, subject to account age. It schedules deletion after 90 days.

Use ordinary app requests for parking saves, enrollments and notification reads. Django can derive those outcomes. The [analytics plan](../docs/analytics-plan.md) separates them from device observations such as scan corrections, reminders opened and comparisons between blocks.

## Browser sessions

The Angular client uses the separate same-origin `/api/v1/web/` namespace. The native-only schema at `/api/schema/` on single-host installations also requires a staff session. Native tokens only work on the bearer routes. The two clients share account records, expiry and password revocation.

* First call `GET web/bootstrap/` to set the readable CSRF cookie and receive `user` (or null), `push_key`, `ticket_push` and, for authenticated sessions, `expires_at`. Only bootstrap, login, signup and password recovery are available without a session in the browser namespace. Copy the latest `csrftoken` cookie to `X-CSRFToken` on unsafe methods including login and signup. Sign-in rotates it.
* Prefix the account routes below with `web/`. Login and signup set a host-only, Secure, HttpOnly, SameSite=Lax `__Host-curbwatch` cookie and return only `user` and `expires_at`. Logout revokes that browser session. Browser endpoints reject authorization headers and return private, non-cacheable responses.
* Prefix parking, vehicles, tickets and notifications with `web/` and include `X-CurbWatch-Owner` with the current user ID to catch cross-tab sign-in changes. Parking writes also require a matching numeric `owner` field alongside consent. Filter a vehicle’s ticket history with `GET web/tickets/?vehicle=<uuid>`. The app uses `GET web/cities/` and `POST web/streets/nearby/` with the same payloads as the public native endpoints.
* `POST web/streets/viewport/` returns all blocks in one city that intersect a map rectangle. Send `code`, `west`, `south`, `east` and `north` in the JSON body. Round the coordinates outward to three decimal places and split larger views into rectangles spanning at most 0.08 degrees on each axis. The response has the nearby format. Merge blocks by key within a single city revision. Empty rectangles return a null snapshot.
* `POST web/streets/overview/` draws all intersecting blocks at city scale. Send the same rectangle fields, up to 0.6 degrees per axis, plus the local `day` (Monday = 0), `start` hour (0–23) and `count` of hourly slots (1–25). The response groups SVG paths by `unrated`, `low`, `moderate`, `high` and `weekday` (weekday totals only). Coordinates are Web Mercator meters with Y increasing south. Empty groups contain an empty string.
* `PUT web/push/` takes a browser PushSubscription JSON object for ticket alerts. `DELETE web/push/` disables ticket push for that session. The existing device endpoints continue to handle native platforms.
* `PUT web/reminders/` replaces the parking schedule for this browser subscription. Send `subscription` and an `events` object mapping `rise`, `ending` or `ended` to future ISO timestamps with offsets within 25 hours. An empty object cancels the schedule. The worker discards stale reminders.

## Friends

The [Friends API guide](FRIENDS.md) covers invitations, sharing, comparisons, awards, activity, groups, Parking Buddy and Wrapped. Use `/api/v1/friends/` for bearer sessions and `/api/v1/web/friends/` for browser sessions. Every browser Friends request requires `X-CurbWatch-Owner`. Friends never receive each other's ticket rows, plates, coordinates or account IDs. The owner's private ticket list now includes `public_id`, an opaque UUID for excluding incorrect matches.

## Accounts

**POST auth/signup/code/** validates the four required fields below and queues a six-digit email code. HTTP 202 means queued. No account, session or cookie is issued. Requesting another code within 60 seconds returns HTTP 429. A replacement invalidates the previous code. HTTP 503 means mail is disabled. The server trims names, normalizes email to lowercase, rejects duplicate email regardless of capitalization and preserves password whitespace. Passwords need at least eight characters and must pass Django's common, numeric and similarity checks.

~~~json
{
  "email": "alex@example.invalid",
  "first_name": "Alex",
  "last_name": "Example",
  "password": "example-only-passphrase-59!"
}
~~~

**POST auth/signup/** accepts the four fields again plus a six-digit string such as `"code": "012345"`. The code is tied to the normalized email and expires 15 minutes after the request or after five incorrect guesses. A valid code is consumed atomically with account creation. HTTP 201 signs the user in. The browser endpoints under `web/auth/` use the same verification flow with CSRF checks and a session cookie. Existing users can continue to log in without a new verification step.

Released native and browser clients omit `code` on **POST auth/signup/**. They still receive a session with `email_verified: false` and an eight-digit verification email when mail is configured. This cancels any pending six-digit challenge for the address. An explicitly supplied code must be a six-digit string. A malformed, expired or incorrect code returns HTTP 400 without creating a user or session.

**POST auth/login/** accepts only the credentials from the signup form.

~~~json
{"email":"alex@example.invalid","password":"example-only-passphrase-59!"}
~~~

Signup returns 201 and login returns 200 with the same response structure.

~~~json
{
  "token": "<opaque token>",
  "expires_at": "2027-01-12T18:00:00Z",
  "user": {"id": 1, "email": "alex@example.invalid", "email_verified": false, "first_name": "Alex", "last_name": "Example"}
}
~~~

Store the token in Keychain. Send `Authorization: Bearer <token>` with private requests. Each login starts a separate 30-day session. The database stores a digest of the token. Changing the password invalidates existing tokens. There is no refresh endpoint.

- **GET auth/me/** returns the user object directly. On 401, clear the invalid token and ask the user to sign in.
- **POST auth/logout/** takes no body, revokes only the current token and returns 204. Clear Keychain and account-specific cached data on sign-out.
- Display field-specific lists on 400, e.g. `{"email":["An account with this email already exists."]}`. Invalid login returns 401 with detail. Signup and login share a limit of 10 requests per minute per client IP. Respect Retry-After on 429.

### Email verification

Read the boolean `email_verified` on the user returned by signup, login, **GET auth/me/** and browser bootstrap. It applies to the account’s current email address. Signup with a valid six-digit code verifies the address. Accounts created without that code and accounts whose email changed may still need verification. Login preserves the current code. Sign-in, sessions and account access continue during verification.

For a returning unverified user, offer to send a code. Both actions below require a signed-in account. The server gets the address from the session. Send the native bearer token or use the browser cookie and current `X-CSRFToken`. On the web, include `X-CurbWatch-Owner` with the current account ID to detect a change of account in another tab.

| Action | Native POST | Browser POST | JSON body |
| --- | --- | --- | --- |
| Send or resend | `auth/email-verification/` | `web/auth/email-verification/` | `{}` |
| Confirm | `auth/email-verification/confirm/` | `web/auth/email-verification/confirm/` | `{"code":"01234567"}` |

- **Send** returns **202** when queued, **204** if already verified and **503** if mail delivery is unavailable. Allow 60 seconds between sends. A new code replaces the previous one.
- **Confirm** requires a string of eight digits, including leading zeros. A code expires after 15 minutes or five incorrect guesses. A **204** consumes it. Refresh **GET auth/me/** or **GET web/auth/me/** to get the updated user. Keep the current session.
- **400** gives a `code` field error for malformed input or `{"detail":"Invalid or expired code."}` for an unusable code. If confirmation may already have succeeded on another device, refresh the user before requesting another code. Keep codes out of URLs, local storage, analytics and logs.
- **401** requires sign-in. On browser **403**, refresh bootstrap and check the current account and CSRF token. On **429**, wait for the `Retry-After` interval. Both endpoints share the signed-in authentication limit of 10 requests per minute per account.

Password recovery uses separate codes. Changing or resetting a password invalidates outstanding verification codes and preserves a previously verified address. A different address requires a new verification.

### Permanently delete the signed-in account

**POST auth/delete-account/** requires a bearer token and a JSON body containing
`{"current_password":"<current password>"}`. The server selects the account from the
session alone. The authentication rate limit applies. On success (204), discard the
local session. An invalid password returns 400 and an expired or revoked token returns 401.

The operation removes all sessions, device registrations, recovery codes, saved stays,
monitored vehicles, private ticket copies, notifications and pending deliveries in one
transaction. It does not affect the city's public records or data stored only on a device.

### Change a password while signed in

**POST auth/password-change/** requires the current bearer token. Send both passwords as JSON strings. Only the signed-in account can change its password. This works with email delivery disabled.

~~~json
{"current_password":"<current password>","new_password":"<different password>"}
~~~

The new password must pass the signup policy. A 400 response gives field errors without ending the session. A missing, expired or revoked session returns 401. The limit is 10 attempts per minute per account.

On **204 No Content**, clear the token from Keychain and return to sign-in. All sessions, push registrations and outstanding reset codes for this account are revoked. Re-register the device after signing in again. When email is enabled, CurbWatch sends a password change notice.

### Recovery and alerts

- **POST auth/password-reset/** takes an email. HTTP 202 is the same for known and unknown addresses. Missing SMTP credentials return 503. Requests for one email are coalesced for a minute.
- **POST auth/password-reset/confirm/** takes email, code (eight digits as a string) and new_password. A new code supersedes the previous one. It expires after 15 minutes or five wrong guesses. HTTP 204 means the password changed and all sessions and device registrations were revoked. Sign in again.
- **PUT devices/current/** registers one push address for the current session. Supply platform (ios or android) and token (APNs bytes as hex or FCM registration string). On iOS include `apns_environment` (`development` or `production`). Older clients may omit it. A mismatch returns 409. Missing credentials for the requested push platform return 503. Repeat after a token change and on each new session. Registration on another account moves the device. **DELETE devices/current/** removes this registration even if provider credentials are missing. Both return 204 on success. Expiry and sign-out end delivery to that session.
- **POST devices/current/test/** takes no body. It queues a fixed test message for the current session’s iPhone only. HTTP 202 confirms queuing. The preview expires after two minutes in the queue. A missing iPhone registration returns 409, missing APNs credentials return 503, and more than three requests per account per minute return 429. No ticket, email or other account alert is generated.

## Signed-in map activity

All city, street, leaderboard, map and activity routes require a bearer session.
The browser uses its own session cookie under `web/`. Requests for a new session
and password recovery remain available before sign-in.

Use `GET maps/catalog/` for the current city publications and their file hashes.
Fetch `GET maps/files/{hash}/` and check the SHA-256 over the decompressed bytes.
The web catalog also lists `web/maps/context/{name}/` layers. Each block's
optional `windows` is a base64 series of run length and value byte pairs. For
Monday-based weekday d, hour h and duration n from 1 to 25, read byte
`(d * 24 + h) * 25 + n - 1`. Low six bits count distinct ticketed days.
The upper two bits give low, moderate or high activity (0, 1, 2). The displayed
percentage is the fraction of comparable days with tickets. Repeated weekday
or weekend peaks can raise the level without changing that fraction.


The **v4** maps for `us-co-boulder` and `us-co-colorado-springs` use `America/Denver`, `weeks=0`, `categories=[]` and city summary `granularity="streets"`. They supply street geometry and address ranges only. Nearby and viewport blocks include stable keys. Treat zero mapped tickets as unavailable history. Activity returns null `chance`. Both cities have `ticket_checks=false` for recurring monitoring.

The `us-co-denver` map uses `America/Denver` and **v3** snapshots. Check for `weeks=0`, `categories=[]` and `citywide` with a numeric `year` and a `categories` object of citation type to count. Sum these counts once per city for the published year through `coverageEnd`. Nearby and viewport responses repeat the citywide figures even when returning a subset of blocks. The city summary has `granularity="citywide"`, `citywide` and `scheduled_blocks`.

Blocks may include a `sweeping` string for an area schedule or night sweeping. They omit ticket counts, masks, fines and weekday history in the snapshot. Zero mapped tickets in the city summary or block search means no block-level data. Activity returns `level="insufficient_data"` and null `chance`. Denver has `ticket_checks=false`.

The default `us-ny-new-york-city` map uses Eastern time and includes the borough in street names. Use the nearby block key for saved stays. A physical segment can have `block=0` and a Queens address range in `from` and `to`. Full aggregate snapshots include a numeric `segment` ID. After a live NYC refresh, `summary.placement` reports borough totals and match counts. The public map excludes account records and vehicle identifiers.

The default `us-dc-washington` map uses `America/New_York`. Keep the quadrant in street names and use the supplied block key. DC blocks can start between hundreds or span multiple hundreds. Use the actual coverage dates for the reporting period. DC supports ticket monitoring. The checks worker needs `CAPSOLVER_API_KEY`.

**GET streets/leaderboards/** returns a signed-in array of cities. Each has `code`, `name`, inclusive local dates `starts_on` and `ends_on`, and lists `most` and `fewest` for the latest seven complete days in that city. Each list contains up to three entries ordered by weekly ticket count, with ties ordered by street name. Each entry has `street`, `tickets` and `tied_streets`. The tie count includes the entry itself and any streets beyond the three shown. Use the street name with the city code when opening the map. A city awaiting publication has null dates and empty lists. Responses can be cached for five minutes.

Each city also returns a `facts` list of up to three public violation categories for that same week. Each item has a stable `kind`, the citywide `tickets` count, a mapped `street` and its share of that count in `street_tickets`. Use the exact city code and street label to open the map. An empty list means no breakdown is available. Older releases may omit `facts`. Clients should skip unknown categories.

~~~json
{"kind":"no_parking","tickets":8631,"street":"MERCER ST · Manhattan","street_tickets":183}
~~~

**POST streets/nearby/** is the normal map request. Send rounded coordinates and an optional radius in meters (100–2000, default 1000). This does not save a stay. The response includes code, revision, truncated and snapshot. A null snapshot means no coverage here. A populated snapshot has the v1 map fields needed by iOS and a stable key on each block. It includes up to the nearest 250 matching blocks from the nearest city. A truncated result is a subset. Never reuse array positions across responses.

~~~json
{"latitude":43.044,"longitude":-76.150,"radius_m":1000}
~~~


| Request | Result |
| --- | --- |
| GET cities/ | Available city codes, state, time zone, coverage, revision, ticket_checks capability, totals and attribution |
| GET cities/{code}/snapshot/ | Offline v1 or v2 JSON compatible with the bundled data. Reuse ETag in If-None-Match for a 304. |
| GET cities/{code}/blocks/?street=example | Case-insensitive substring search. Returns block keys, numbers, streets, ticket counts and revision. |
| POST cities/{code}/nearest/ | Send latitude and longitude as JSON numbers. Returns nearest block with distance in meters, or 404 beyond 150 m. This lookup does not save a stay. |
| GET cities/{code}/blocks/{key}/activity/?start=2026-12-13T18:50:00Z&hours=2 | Activity for a planned stay. Without hours, use the selected instant's hour. Without start, use now. |

The `us-md-montgomery-county` map covers downtown Bethesda. This **v2** snapshot uses `weeks=0` and `summary.granularity="weekday"` on the city. Each block has a `weekdays` array of seven nonnegative integer ticket counts, Monday first. Their sum equals `tickets`. Blocks omit `slots`. Use the inclusive `coverageStart` and `coverageEnd` dates. A zero means no matched citations in this release. Activity estimates return `comparable_days=0`, null `chance` and `ticketed_days`, and `level="insufficient_data"`. V1 hourly masks remain unchanged.

The city summary's tickets count covers mapped tickets in the activity window. When a full archive sync has completed, summary.history also reports retained records, currently published records, first_issued and last_issued dates, window_total before matching locations, window_unmapped and outcomes. With outcomes set to "all", a later dismissal, appeal or void leaves the original issuance in activity counts. The offline seed alone does not include archive metadata.

Use the city code returned by Nearby. The default cities are `us-ny-buffalo`, `us-ny-syracuse`, `us-dc-washington` and `us-ny-new-york-city`. Use the API's key for a block. The bundled Swift array index changes between versions. Refresh city data when the revision changes.

Timestamps need a UTC offset or Z. The city clock determines the weekday and hours. A planned stay of 1–24 hours includes each wall-clock hour with at least 15 minutes of overlap. The response includes weekday (Monday = 0), start_hour, hour_count, comparable_days, ticketed_days, chance, level and revision.

A chance of 0.25 means at least one ticket occurred on that block during the window on a quarter of comparable weekdays. It says nothing about the odds for an individual car or permission to park. Count each date once across overlapping hours. With fewer than four weeks or no tickets anywhere on that block, chance and ticketed_days are null and level is insufficient_data. A quiet window on an observed block returns zero. Base thresholds are 0.25 for moderate and 0.60 for high. The weekday peak model can raise these activity levels when there is a recurring pattern.

## Saved parking

**POST parking/** saves a stay for the signed-in account. Explain what is saved and how long it is retained before the driver taps **I Parked Here**. This action saves to the account automatically. Send `consent: true` with that save and subsequent updates. The client generates one UUID per stay and reuses it for retries. block_key is optional. location_source is gps, blockCenter or unknown.

~~~json
{
  "client_id": "476a2b9c-306d-42e8-8947-32cb3c824595",
  "city": "us-ny-syracuse",
  "start": "2026-12-13T18:50:00Z",
  "hours": 2,
  "latitude": 43.06073,
  "longitude": -76.09454,
  "location_source": "blockCenter",
  "consent": true
}
~~~

The initial write returns 201. Retry the same body for 200. Submit extend=true with a greater hours value to extend an active stay. Resubmit with left_at when the user explicitly leaves. The planned end does not set departure. A conflicting edit returns 409. Restarting uses a new UUID. **GET parking/** lists retained history newest first. There is no automatic deletion.

## In-app policies

**GET web/legal/** and **GET legal/** return the public privacy policy and terms as ordered
arrays of plain text blocks under `privacy` and `terms`. Each block has `kind` (h2, p or li)
and `text`. No account or session is required.

## One-time Fort Collins search

**POST vehicles/{id}/fort-collins/** or **POST web/vehicles/{id}/fort-collins/** requires the signed-in driver to confirm sending the selected registration to Fort Collins Parking Services (T2) each time. Send `{"plate":"00TEST","state":"CO","confirmed":true}`. The vehicle ID, owner, plate and state must match a current subscription. The two clients share a limit of 10 requests per hour per account.

A 200 response with `{"result":"no_vehicle_match"}` means the provider did not recognize the vehicle. Recent tickets can be missing. A `review_required` result means the response could not be verified. HTTP 503 means the check was unavailable. None of these establishes a zero balance, changes ticket history or starts monitoring in Fort Collins.

## Optional vehicle monitoring

Both clients share an account limit of five active registrations, three additions in any hour and five in any 24 hours. A normalized plate and state count once across cities and license types. Only the first city starts a registration. Only deleting the final monitor for that registration frees a spot. Re-enrollment counts as a new addition. Validation failures and retries of an active registration do not spend another addition. The separate request throttle of 10 enrollment requests per hour still covers retries.

For both garage and single-city enrollment, HTTP 409 with `code=plate_capacity` means the account is full. HTTP 429 with `code=plate_add_limit` includes `Retry-After` in seconds. Display the `detail` string and keep the draft. Users can still stop monitoring at either limit. The account garage separately holds five cars. A full garage returns HTTP 409 with `code=garage_capacity`. Removing a garage vehicle leaves account monitoring unchanged.

Before confirmation, tell drivers that checks expand automatically to newly supported locations. This applies to garage saves and individual city enrollments. Ticket-only Maryland issuers require separate consent and never trigger expansion on their own. A single-city save selects just that city among currently available locations. New coverage inherits the registration’s alert preference and uses no extra plate slot or addition. NYC requires a supplied license type. See **GET vehicles/** for the current subscriptions.

**POST vehicles/garage/** and **POST web/vehicles/garage/** handle signed-in garage saves. Submit `{"plate":"00TEST","state":"NY","license_type":"PAS","confirmed":true}` after the driver confirms the combined save and recurring checks. The server enrolls the plate in each installed location that offers garage checks for that registration. Only NYC uses the license type. Responses contain a list of the resulting subscriptions. The request is atomic and repeatable. It preserves existing ticket history and check times. Validation failures create no subscriptions. Adding a vehicle and checking tickets both require a CurbWatch account. Existing local entries are never uploaded automatically.

All five bundled cities default to `ticket_checks=true`. Only offer monitoring when the city's ticket_checks is true. A user must authorize recurring lookups. Syracuse sends the plate alone to the municipal portal. State is a local label. Review the portal's results for plate collisions before relying on them.

Syracuse `status_id=13` means `Adjudication pending`. The city may still report a positive `balance_cents` while the ticket is contested. The garage shows this amount separately from money owed or paid. The developer API includes it in `known_balance_cents` and excludes the ticket from the `outstanding` count and filter until a decision is reported.

Buffalo (`us-ny-buffalo`) checks the plate and state against PayIt. Only a complete response with a matching registration and an explicit empty citations array confirms zero tickets. Positive fields are provisional. Failed checks preserve prior results.

For NYC, send `{"city":"us-ny-new-york-city","plate":"00TEST","state":"NY","license_type":"PAS","confirmed":true}` to **POST vehicles/**. Supply the registration type explicitly. Supported codes are PAS, COM, OMT, OMS, SRF, APP, MOT, ORG, IRP, TRC, LMB, OMR, CMB, MED, SPO, PSD and OML. Omit this field for other cities. The same plate and state can be enrolled under different NYC registration types.

**GET vehicles/** includes `source_updated_at` for the last reconciled NYC release and `last_success` for the actual lookup. Both can be null. **GET tickets/?vehicle={uuid}** limits paginated history to one account vehicle. NYC uses opaque summons numbers, a local `issue_day`, text `status` and nullable `balance_cents` and `fine_cents`. Missing amounts are unknown. Historical entries can outlast their appearance in the source. NYC also sends alerts for changes to the reported balance after the initial baseline.

**Separately enrolled Maryland issuers** appear in `GET cities/` and `GET web/cities/` with `summary.ticket_only=true`, `summary.provider`, `summary.portal`. This marker governs enrollment. Passport agencies publish version 4 streets with zero weeks and no risk estimates. Baltimore publishes a map after its first archive import. Check `ticket_checks` before offering a new subscription. Use the existing authenticated `POST vehicles/` or `POST web/vehicles/` with the selected city code, plate, two-letter registration state and explicit confirmation. The 50 states and DC are supported. Each agency requires a separate opt-in. These issuers are excluded from automatic garage enrollment. A subscribed issuer is checked about hourly, with retries after failures. Older records missing from an open-citation response remain in history.

Montgomery County monitoring uses `city=us-md-montgomery-county`, `plate`, `state` and `confirmed=true`. The county portal accepts the 50 states and DC. Garage saves skip the county for unsupported registrations. The first success establishes a baseline. An unfamiliar response leaves the last successful data in place. The parser rejects incomplete lists and reports its first positive result for verification. The app reads saved tickets in pages of 50 with `GET tickets/?vehicle={uuid}&page=1` or the matching browser route. Continue until `next` is null. The change preview on a developer check receipt is limited to 50. The saved history includes all validated rows. The county's public street data has no plate numbers.

DC monitoring uses `city=us-dc-washington` and sends the plate and registration state to DC DMV. The CAPTCHA image alone goes to CapSolver. DC ticket details contain `issued_on`, `issued_at=null`, `time_source=date_only`, `description`, `location_name`, `balance_cents` and the portal's status category. The portal lists tickets currently due. Missing tickets retain their last observed details; they are not automatically marked paid or dismissed. Lookup failures retain existing tickets and do not advance `last_success`.

- **POST vehicles/** accepts `{"city":"us-ny-syracuse","plate":"DEMO-123","state":"NY","confirmed":true}`. This registers recurring checks. It does not preview a plate or verify ownership. Use mocked providers for tests.
- **GET vehicles/** includes last_success and consecutive failures. A failed check does not clear tickets.
- **GET tickets/** lists normalized details by vehicle. Monetary fields use integer cents.
- **GET notifications/** lists new and changed ticket events. **POST notifications/{id}/read/** marks one read. The first check establishes a baseline. Subsequent new tickets and status changes also queue enabled email and device alerts. Other changes stay in the inbox.
- **PATCH vehicles/{uuid}/** accepts and returns `{"notifications_enabled":false}` or the equivalent with `true`. The choice applies to the same plate and state in all cities for this account. It silences new inbox items, email and push notifications and cancels pending deliveries. Ticket checks, history and developer webhooks continue.
- **DELETE vehicles/garage/{uuid}/** and **DELETE web/vehicles/garage/{uuid}/** use any subscription ID for the signed-in driver to stop all checks for that plate and state in one transaction. Confirm before deleting. This removes the associated tickets and notifications, leaving the garage and parking stays intact.
- **DELETE vehicles/{uuid}/** stops that subscription and removes its tickets and notifications. Automatic expansion leaves stopped subscriptions alone. Removing the last subscription for a plate and state ends future expansion. Parking history is independent.

## Account storage

The native and browser namespaces both expose the following authenticated routes. Responses are private and non-cacheable. The browser supplies its owner header and CSRF token on writes.

- GET account-data/ returns profile preferences, the current stay and garage cars for the authenticated user. PUT account-data/ updates only supplied preference fields. Profile name and email are separate from sign-in credentials.
- The optional `tourTips` preference is a list of seen tips. Accepted names are `welcome`, `search`, `risk`, `hourly`, `parked`, `vehicles`, `discover`. Writes merge with previously seen tips for the signed-in account. Replaying the tour does not reset that history.
- POST vehicles/garage/ accepts an optional `notifications_enabled` flag (defaults to true for a new registration) and an optional car object with a name, plate theme, dates in epoch milliseconds and Syracuse ticket snapshots. It stores one garage car and the city enrollments atomically. Set importing to true for earlier device records. A conflict retains the source for review. Device observations never generate server notifications or replace provider results.
- PUT garage-cars/{id}/ requires the revision, name and ticket list. A stale revision returns 409. DELETE garage-cars/{id}/?revision=N removes the garage entry. Use the existing per-city stop command separately to cancel checks.
- POST parking/ accepts current and display metadata. Supply replaces with the previous active client UUID on restart. Only one stay can be current per account. A reported departure clears the pin. Earlier records without current remain historical.
