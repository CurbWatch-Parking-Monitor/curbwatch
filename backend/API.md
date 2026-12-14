# CurbWatch mobile API

Base path `/api/v1/`. Keep trailing slashes. Use JSON request bodies and HTTPS. List responses contain count, next, previous and results, with up to 50 items per page. The OpenAPI schema lives at `/api/schema/` outside the versioned prefix.

## Accounts

**POST auth/signup/** creates an account and signs the user in. All four fields are required. The server trims names, normalizes email to lowercase, rejects duplicate email regardless of capitalization and preserves password whitespace. Passwords need at least eight characters and must pass Django's common, numeric and similarity checks.

~~~json
{
  "email": "alex@example.invalid",
  "first_name": "Alex",
  "last_name": "Example",
  "password": "example-only-passphrase-59!"
}
~~~

**POST auth/login/** accepts only the credentials from the signup form.

~~~json
{"email":"alex@example.invalid","password":"example-only-passphrase-59!"}
~~~

Signup returns 201 and login returns 200 with the same response structure.

~~~json
{
  "token": "<opaque token>",
  "expires_at": "2027-01-12T18:00:00Z",
  "user": {"id": 1, "email": "alex@example.invalid", "first_name": "Alex", "last_name": "Example"}
}
~~~

Store the token in Keychain. Send `Authorization: Bearer <token>` with private requests. Each login starts a separate 30-day session. The database stores a digest of the token. Changing the password invalidates existing tokens. There is no refresh endpoint.

- **GET auth/me/** returns the user object directly. On 401, clear the invalid token and ask the user to sign in.
- **POST auth/logout/** takes no body, revokes only the current token and returns 204. Clear Keychain and account-specific cached data on sign-out.
- Display field-specific lists on 400, e.g. `{"email":["An account with this email already exists."]}`. Invalid login returns 401 with detail. Signup and login share a limit of 10 requests per minute per client IP. Respect Retry-After on 429.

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

- **POST auth/password-reset/** takes an email. HTTP 202 is the same for known and unknown addresses. Mail must be enabled or the response is 503. Requests for one email are coalesced for a minute.
- **POST auth/password-reset/confirm/** takes email, code (eight digits as a string) and new_password. A new code supersedes the previous one. It expires after 15 minutes or five wrong guesses. HTTP 204 means the password changed and all sessions and device registrations were revoked. Sign in again.
- **PUT devices/current/** registers one push address for the current session. Supply platform (ios or android) and token (APNs bytes as hex or FCM registration string). Repeat after a token change. Registration on another account moves the device. **DELETE devices/current/** disables this registration. Both return 204. Expiry and sign-out end delivery to that session.

## Public activity

**POST streets/nearby/** is the normal map request. Send rounded coordinates and an optional radius in meters (100–2000, default 1000). This does not save a stay. The response includes code, revision, truncated and snapshot. A null snapshot means no coverage here. A populated snapshot has the v1 map fields needed by iOS and a stable key on each block. It includes up to the nearest 250 matching blocks from the nearest city. A truncated result is a subset. Never reuse array positions across responses.

~~~json
{"latitude":43.044,"longitude":-76.150,"radius_m":1000}
~~~


| Request | Result |
| --- | --- |
| GET cities/ | Available city codes, state, time zone, coverage, revision, ticket_checks capability, totals and attribution |
| GET cities/{code}/snapshot/ | Offline v1 JSON compatible with the bundled data. Reuse ETag in If-None-Match for a 304. |
| GET cities/{code}/blocks/?street=example | Case-insensitive substring search. Returns block keys, numbers, streets, ticket counts and revision. |
| POST cities/{code}/nearest/ | Send latitude and longitude as JSON numbers. Returns nearest block with distance in meters, or 404 beyond 150 m. This lookup does not save a stay. |
| GET cities/{code}/blocks/{key}/activity/?start=2026-12-13T18:50:00Z&hours=2 | Activity for a planned stay. Without hours, use the selected instant's hour. Without start, use now. |

The city summary's tickets count covers mapped tickets in the activity window. When a full archive sync has completed, summary.history also reports retained records, currently published records, first_issued and last_issued dates, window_total before matching locations, window_unmapped and outcomes. With outcomes set to "all", a later dismissal, appeal or void leaves the original issuance in activity counts. The offline seed alone does not include archive metadata.

Use `us-ny-syracuse` for the first city. Use the API's key for a block. The bundled Swift array index changes between versions. Refresh city data when the revision changes.

Timestamps need a UTC offset or Z. The city clock determines the weekday and hours. A planned stay of 1–24 hours includes each wall-clock hour with at least 15 minutes of overlap. The response includes weekday (Monday = 0), start_hour, hour_count, comparable_days, ticketed_days, chance, level and revision.

A chance of 0.25 means at least one ticket occurred on that block during the window on a quarter of comparable weekdays. It says nothing about the odds for an individual car or permission to park. Count each date once across overlapping hours. With fewer than four weeks or no tickets anywhere on that block, chance and ticketed_days are null and level is insufficient_data. A quiet window on an observed block returns zero. Moderate starts at 0.25, high at 0.60.

## Saved parking

**POST parking/** saves a stay for the signed-in account only after explicit consent. Show what is being saved and how long it is retained before enabling upload. The client generates one UUID per stay. block_key is optional. location_source is gps, blockCenter or unknown.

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

## Optional vehicle monitoring

Only offer monitoring when the city's ticket_checks is true. A user must authorize recurring lookups. Syracuse sends the plate alone to the municipal portal. State is a local label. Review the portal's results for plate collisions before relying on them.

- **POST vehicles/** accepts `{"city":"us-ny-syracuse","plate":"DEMO-123","state":"NY","confirmed":true}`. This registers recurring checks. It does not preview a plate or verify ownership. Use mocked providers for tests.
- **GET vehicles/** includes last_success and consecutive failures. A failed check does not clear tickets.
- **GET tickets/** lists normalized details by vehicle. Monetary fields use integer cents.
- **GET notifications/** lists new and changed ticket events. **POST notifications/{id}/read/** marks one read. The first check establishes a baseline. Subsequent new tickets and status changes also queue enabled email and device alerts. Other changes stay in the inbox.
- **DELETE vehicles/{uuid}/** stops monitoring and removes that account's associated tickets and notifications. Parking history is independent.
