# CurbWatch Friends API

Friends connects two signed-in accounts. Jacob sends a request. Tony accepts once. Each person's Friends list now includes the other. Friends get a chosen name, handle and friendship date. Sharing statistics requires a separate choice from the person who owns them. The API never gives a friend an account ID, email, plate, ticket row or location.

## Getting started

Friends is available to signed-in users after the normal database migrations, through `0019_social_push`. Show the Friends entry even before profile setup. For local invite links, point `WEB_ORIGIN` at your web app.

Use the same contract on both clients. Keep trailing slashes, use JSON and treat all IDs as opaque UUID strings. All timestamps are ISO 8601 UTC.

| Client | Base path | Authentication |
| --- | --- | --- |
| Native | `/api/v1/friends/` | Send the existing `Authorization: Bearer <session>` header. Staff can view the [private reference](https://admin.curbwatch.io/admin/api-docs/) on deployments that include Friends. |
| Web | `/api/v1/web/friends/` | Use the same-origin browser session and **always** send `X-CurbWatch-Owner` with your own signed-in user ID. On writes include the latest `csrftoken` cookie value in `X-CSRFToken`. Use `GET /api/v1/web/bootstrap/` to restore the account and CSRF cookie. Omit Authorization. |

List responses use `{"count":0,"next":null,"previous":null,"results":[]}` with up to 50 entries per page. Use `?page=2` for later pages. Refresh after changes, on foreground and when opening Friends. While waiting for a response, poll the relevant list every 10 seconds while visible. Stop when leaving the screen. Clear data on account changes, sign-out or loss of session. Keep Friends out of offline caches and queued writes.

## Connect two people

1. **Set up my profile.** Call `GET profile/`. If it returns `{"profile":null}`, show the handle form before creating a link or sending a request. A signed-in person can preview a link before choosing a handle.
2. **Show my QR or share a link.** Tony calls `POST links/` with `{}`. Render the returned `url` as a QR locally or pass it to the share sheet. Show the expiry. Anyone with the link can ask Tony to connect.
3. **Review the invitation.** Jacob opens the link. After sign-in, call `POST links/preview/` with `{"token":"<token>"}`. Show the owner's handle, display name, Jacob's own handle and a **Send friend request** button. Opening, previewing or signing in never sends a request.
4. **Send.** On that button only, Jacob calls `POST requests/` with `{"token":"<token>"}`. Alternatively use `{"handle":"tony"}` if Tony accepts exact-handle requests. Show the returned state. If both people sent requests, one sees **Received** and still has to tap **Accept**.
5. **Accept.** Tony opens `GET requests/?direction=received`, checks Jacob's handle and optionally compares the phrase with Jacob in their existing chat. Tony calls `POST requests/{id}/accept/` with `{}`. Both clients refresh their requests and Friends lists. The original request ID now identifies the friendship. No second request is needed.

**Invite URL.** Expect `<WEB_ORIGIN>/#settings/friends/<token>`. Validate the origin, route and 43-character base64url token. Move it to memory and clear the fragment with history replacement before showing the preview. Keep it in memory across sign-in. If it is lost, ask the person to reopen the link. Never pass it in an API path, query string, analytics event or error report. Don't send the URL to a third-party QR service.

## Profiles and links

| Method and path | Body and result |
| --- | --- |
| `GET profile/` | Returns `{"profile":null}` or the profile envelope below. |
| `PUT profile/` | Send the inner profile object. Returns the saved profile envelope. Omitted name and request preference reset to an empty string and false. |
| `GET links/` | Returns `{"link":null}` or `link` containing only `id`, `created_at` and `expires_at`. |
| `POST links/` | Send `{}` to create or `{"replace_id":"<active-link-id>"}` to confirm replacement. Returns 201 with `id`, `created_at`, `expires_at`, `url` and `token` at the top level. Only this response contains the secret. |
| `POST links/preview/` | Send `{"token":"<token>"}`. Returns `owner` with only `handle` and `display_name`, plus top-level `expires_at`. |
| `DELETE links/{id}/` | Returns 204. Revokes your link and closes its pending requests. |

~~~json
{
  "profile": {
    "handle": "tony",
    "display_name": "Tony",
    "allow_handle_requests": false
  }
}
~~~

Handles are 3–24 ASCII letters, numbers or underscores, starting with a letter. A leading @ is optional on input. Show @ in the UI. Responses use lowercase without @. The optional display name is a single line of up to 50 characters. Render it as plain text and keep the handle visible. A handle change requires resolving pending requests and invalidates the old link. Exact-handle requests default to off. There is no address book or user directory.

One active link lasts 24 hours. Warn before replacing it because replacement, revocation and expiry cancel every pending request made through that link. If several people ask, **only the person Tony accepts becomes his friend**. That acceptance closes the link and its remaining requests. Individual declines or cancellations leave the link available. Direct requests expire after seven days.

## Requests, friends and blocks

| Method and path | Result |
| --- | --- |
| `GET requests/` | Pending connections, newest first. Use `?direction=received` or `?direction=sent` for each tab. Use the received page's `count` for the badge. |
| `POST requests/` | Send exactly one of `token` or `handle`. Returns 201 for a new request or 200 for an existing connection. Render the returned state. |
| `POST requests/{id}/accept/` | Recipient only. Returns 200 and the accepted connection, including on retry. |
| `POST requests/{id}/decline/` | Recipient only. Returns 204. Another request from this sender is suppressed for up to 24 hours. |
| `POST requests/{id}/cancel/` | Sender only. Returns 204. |
| `GET` at the base path | My accepted friends, newest friendship first. |
| `GET {id}/` | One of my accepted connections. |
| `DELETE {id}/` | Returns 204. Removes the friendship from both accounts. |
| `POST blocks/` | Send `{"connection_id":"<pending-or-accepted-id>"}`. Returns 201 with `id`, `target` (name and handle) and `created_at`. Removes the connection and stops requests in either direction. |
| `GET blocks/` | My blocks, newest first. |
| `DELETE blocks/{id}/` | Use the **block ID**. Returns 204. A fresh request and acceptance are needed to reconnect. |

A pending connection from Tony's perspective looks like this.

~~~json
{
  "id": "d77961b1-352a-4084-abba-bb7722d3ef51",
  "state": "received",
  "peer": {"handle":"jacob","display_name":"Jacob"},
  "created_at": "2026-12-14T18:10:00Z",
  "expires_at": "2026-12-15T18:00:00Z",
  "accepted_at": null,
  "phrase": "blue umbrella 0421"
}
~~~

Jacob sees `"state":"sent"` and Tony as `peer`. Once accepted, both see `"state":"friends"`, a shared `accepted_at`, `expires_at: null` and an empty phrase. Use `accepted_at` for **Friends since**. The phrase is a visual check, never a credential. A new request after removal has a new ID. For abuse reports open the site's `/contact/#report-abuse` page without appending account or invitation data.

## Recovery

- **400** — Display field errors or a validation message. Check the handle, token format and request body.
- **401 / 403** — Restore the correct session, owner and CSRF state. Never retry an approval automatically under another account.
- **404** — Refresh the relevant list. For unavailable links or handles use a neutral message such as “This invitation is unavailable.” Avoid guessing whether someone has blocked the user.
- **409** — Read `code` and `detail`. `profile_required` opens setup. `handle_taken` needs another handle. `pending_requests` requires resolving requests before a rename. `active_link` requires explicit replacement. `pending_limit` means 25 outgoing requests are already open.
- **429** — Respect `Retry-After` in seconds. Hourly account limits are 10 profile writes, 20 link creations, 60 previews and 40 sends. Source IP limits are five times those amounts. Private app requests also share the existing 120 per minute limit.

If a write times out, refresh the corresponding list before showing actions again. A new invitation must never be accepted using an old request ID.

## Profile statistics and sharing

1. Use `GET selection/` and `PUT selection/` with both arrays, for example `{"vehicles":["<vehicle UUID>"],"excluded":["<ticket public_id>"]}`. Select from the owner's monitored vehicles. The owner's ticket list includes each `public_id`. New vehicles stay outside this selection until chosen. Saving replaces the whole selection, clears the equipped badge and clears old outgoing activity.
2. Use `GET stats/?period=all` for personal figures. Statistics use `period=month`, `year` or `all`, defaulting to all. Periods start on the first day of this month or year in Eastern time. Label results and missing coverage according to [Reading Friends statistics](FRIEND_STATS.md).
3. Use `GET {id}/sharing/` to read **my choices for this person**. Use the same JSON shape for `POST {id}/sharing/preview/` and `PUT {id}/sharing/`. Preview returns what the other person could see. PUT replaces the whole grant, so submit the complete intended selection. Empty `{}` withdraws all sharing.
4. A sender or acceptor can include these choices in the optional `sharing` field when sending a request or accepting it. An existing request can be edited through its own sharing route. Nobody can read the other person's statistics before acceptance. Retrying a send or acceptance does not overwrite later decisions.
5. Use `GET {id}/stats/` for their shared card and `GET {id}/compare/` for `peer` and `me` over the same window. Only show returned fields. A missing field is private. With no shared metrics the card is empty. Never display a missing or incomplete result as a clean record.

Example grant for ticket counts, a board and activity, without finances or older history.

~~~json
{
  "metrics": ["counts", "activity"],
  "boards": ["most_wanted"],
  "extra_badges": [],
  "history": false
}
~~~

Choose independently from `counts`, `fines`, `payments`, `streaks`, `categories`, `badges` and `activity`. A metric alone does not enter a board. Badges and events also require the underlying facts. A historical grant allows earlier records. Otherwise the first eligible day is the day after acceptance because providers may supply only an issue date. When `window.empty` is true, the first eligible day has yet to arrive. A null start denotes unrestricted history. Preview again before expanding access. Withdrawn permissions affect future reads and cannot recall copies already seen.

## Leaderboards, awards and badges

Use `GET leaderboard/?board=most_wanted&period=month` for a paginated ranking, including the actual comparison dates. Board defaults to `most_wanted`, period to `month`. The viewer's entry has a null `friendship_id`. A friend must share both the board and its metric with this viewer. Only complete, comparable scores are ranked. Ties share rank. The all-time board uses the viewer's current uninterrupted monitoring window. No eligible observation period means no ranking.

| Board | Metric | Score |
| --- | --- | --- |
| `most_wanted` | counts | Dated tickets |
| `biggest_taxpayer` | fines | Base fines in cents |
| `most_paid` | payments | Reported payments in cents |
| `law_abiding_citizen` | streaks | Longest clean run in days |
| `high_roller` | fines | Largest single fine in cents |
| `repeat_offender` | categories | Most tickets in one broad category |
| `most_improved` | counts | Drop from the same window last year. Use month or year only. |

`GET awards/?month=2026-01` defaults to the preceding calendar month. Allow seven complete days after month end. Positive first-place results require at least two eligible entrants. `ticket_free_month` needs full coverage. Late reports can still correct an award.

`GET badges/` returns earned badge codes and the equipped title. `PUT badges/` with `{"badge":"first_offense"}` equips one earned badge. Use null to clear. Basic titles include `first_offense`, `city_sponsor`, `municipal_investor`, `urban_legend` and `inflation`. Additional facts require the corresponding entry in `extra_badges` as well as badges and their source metrics. These are `speedrun` (two tickets on one day), `tourist` (three cities), `reformed_citizen` (90 clean days after five tickets) and `local_celebrity` (first on an individually shared year-end board). An equipped title is visible only if the viewer may see the badge.

## Activity

- Read `GET feed/` or `GET feed/?sent=true`. Each post has an opaque ID, friendship ID, peer, event, value, day and optional reaction. Events include `ticket`, `badge`, `streak` (days), `rank` (board and rank) and `award` (month and board). A rank or award is scoped to the reader's competition. Its author sees only an explicit reaction in the sent view. Read activity online and refresh on return to the app.
- Send `PUT feed/{id}/reaction/` with `{"reaction":"🎉"}`. Choose 😂, 💀, 🫡, 😭, 🎉 or 🎫. Undo with DELETE. Only the recipient can react. Only the recipient and author can see that reaction.
- Use `GET {id}/mute/` and `PUT {id}/mute/` with `{"muted":true}` for one incoming friendship. Use `POST feed/{event_id}/report/` with a `message` to send an abuse report and get a reference.
- See [activity alerts](FRIEND_PUSH.md) for consent per signed-in device. No push action should carry personal details or open stale data.

## Groups, timers and Wrapped

Use the [group, challenge and Parking Buddy guide](FRIEND_GROUPS.md) for invitation previews, audience confirmations, group choices, ticket-free months, rivalries and one-stay reminders. Follow the [Wrapped guide](FRIEND_WRAPPED.md) to show the exact SVG, collect each contributor's approval and export the approved image.
