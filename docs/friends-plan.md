# CurbWatch Friends

**Implementation plan for iPhone and the installable web app.** Start with a free, private Friends list. Jacob sends a request, Tony accepts once, and both see each other under **Friends**. Neither person has to add the other back. Build the games and comparisons on that same relationship.

| Release | What two friends can do |
| --- | --- |
| 1 · Friends | Connect by QR, link or exact handle. Review requests and manage the mutual list. |
| 2 · Profiles | Decide what each friend can see, preview it and compare ticket stats. |
| 3 · Leaderboards | Switch time periods, compete for monthly awards and equip a badge. |
| 4 · Activity | Share selected milestones and react to them. |
| 5 · Groups | Start a challenge or rivalry, or share a timer with a parking buddy. |
| 6 · Wrapped | Preview a personal year in review or make a group receipt together. |

## 1. Add a friend

Open the profile button → **Friends**. Keep the map controls where they are. Show **Add friend**, **Requests** with a count of incoming requests, and **My friends** with a search field that filters only the signed-in person's friends. Show an empty state with **Show my QR** and **Share link**. No vehicle or ticket is required.

On first use, choose a unique `@handle` and an optional display name. Show exactly how this identity will appear to another person. Keep sign-in names, email, local profile photos and the rest of the device profile private. Offer exact-handle requests as an opt-in alternative to sharing a link. Leave out public profiles, contact uploads, suggested friends and browsing someone else's friend list.

### The first two-person test

| Step | Tony's screen | Jacob's screen |
| --- | --- | --- |
| 1 | Taps **Add friend → Show my QR**. Can also share the same link in a message. | Scans Tony's QR or opens the link. |
| 2 | Still has no requests. | Signs in if needed. Sees Tony's chosen name and handle, his own signed-in handle and **Send friend request**. Can back out. |
| 3 | **Received** shows “Jacob · @jacob wants to be friends” with **Accept**, **Decline** and **Block**. | Taps **Send friend request**. **Sent** shows “Waiting for @tony” and **Cancel request**. |
| 4 | Taps **Accept**. Jacob appears under **My friends** with the date they became friends. | Tony appears under **My friends** on refresh. The pending request disappears. |
| 5 | Opens Jacob's card to see their friendship and manage it. | Can independently remove Tony or block future requests. |

**The person who shows a QR approves the person who scanned it.** Creating or forwarding a link never counts as permission to connect with whoever opens it. If Jacob shares his QR instead, Tony sends the request and Jacob approves. For a direct request, Jacob enters Tony's exact handle and taps **Send**. Only Tony can accept. Both routes end in the same mutual friendship.

Explain the approval step directly under the QR.

> Anyone with this link can ask to be your friend. You'll choose who to accept. Your ticket history stays private.

Show a different short phrase on each request, visible only to its two participants. If two people respond to the same link, Tony can ask Jacob which phrase he sees, such as “blue umbrella”, in person or in their existing chat. The phrase helps identify the right request. It cannot authorize an action.

### What can each person see?

| State | Visible information | Available actions |
| --- | --- | --- |
| Signed out or link preview bot | Generic CurbWatch page | Sign in or create an account. Opening the URL changes nothing. |
| Signed in with a valid link | Only the link owner's chosen name and handle | Send a request or leave. |
| Pending | Chosen identities, request direction, matching phrase and expiry | Recipient accepts, declines or blocks. Sender can cancel. Neither can see stats. |
| Friends | Chosen identities and friendship date. Later releases add only the stats each person selects. | View friend, change sharing, remove, block or report. |
| Declined, cancelled or expired | No friendship and no shared data | Clear the request. Allow a fresh request subject to cooldowns. |
| Removed or blocked | Remove both list entries and access in both directions | Reconnecting requires a new request and acceptance. Blocking also prevents new requests in either direction. Unblocking restores nothing. |

### Build order for the first release

Start with the database and a test that creates a request as Jacob, accepts it as Tony and reads both lists. Next expose the operations to both apps. Complete the link flow on web so a QR has a working destination, then add iPhone sharing and scanning. Run the cross-device checks below before exposing any statistics.

### A. Store one relationship per pair

- Add a separate social profile alongside the [Django user model](../backend/core/models.py). Keep email login unchanged. Require a unique normalized handle, show it next to the display name and prevent ambiguous handle changes during pending requests. Use opaque IDs in client responses. The existing [account serializer](../backend/core/accounts.py) includes private identity fields and must stay owner-only.
- Store the link owner, token digest, creation and expiry times, revocation and successful use. Generate a fresh random 32-byte token. Offer **Revoke link** and **New code**. Proposed defaults are one active link per person, 24 hours to use it and one accepted friendship per link. Show the expiry on the QR screen.
- Store the two account IDs in a fixed order, with a unique constraint on the pair and a check against self-requests. Record the requester, recipient, request UUID, optional source link, expiry and acceptance time. Use one pending or accepted row for both lists. Keep blocks directional and independent of that row.
- Only the authenticated recipient can transition a live pending request to accepted. Lock the link and pair consistently, check both accounts, blocks and expiry again, then accept and consume the link in one transaction. Invalidate sibling requests from the same link. A scan, preview, declined request or stranger's pending request cannot use up the link.
- Expiring, replacing or revoking a link closes pending requests from it. Direct requests expire after seven days. A repeat send returns the existing state. A crossed request opens the incoming request for review. Never auto-accept. Give every new request a fresh UUID so an old **Accept** cannot approve a later request.
- Remove the pair and its sharing settings on unfriend. Blocking also cancels pending requests. Deny access for inactive accounts and clean up social records on account deletion. Expire old requests and links with a scheduled job and enforce deadlines during reads and writes even if that job runs late.

### B. Add private app endpoints

Share Django business logic between native [bearer sessions](../backend/core/auth.py) at `/api/v1/friends/` and [browser sessions](../backend/core/web.py) at `/api/v1/web/friends/`. Require CSRF on browser writes and a matching `X-CurbWatch-Owner` on browser Friends requests. Derive the actor from the session. Keep friends out of developer REST, MCP, webhooks and public city data.

| Proposed operation relative to the Friends root | Result |
| --- | --- |
| `GET profile/`, `PUT profile/` | Read or set my social identity and whether I accept requests by handle. |
| `GET links/`, `POST links/`, `DELETE links/{id}/` | Show my active link's ID and expiry, create or explicitly replace a link, or revoke it. Return the raw token only on creation. Warn before replacing a link with pending requests. |
| `POST links/preview/` | Validate a token from the request body and return the minimal preview without creating a request. |
| `GET requests/`, `POST requests/` | List my incoming and outgoing requests or send one using a token or exact handle. |
| `POST requests/{id}/accept/`, `decline/`, `cancel/` | Enforce the correct actor and return the resulting state. Retries cannot duplicate a friendship or notification. |
| `GET` at the root, `GET {id}/`, `DELETE {id}/` | List my accepted friends, open one friendship or remove it for both people. |
| `GET blocks/`, `POST blocks/`, `DELETE blocks/{id}/` | Manage my blocks using an accessible request or friendship as the source. |

Filter every lookup by the signed-in participant. Paginate lists. Return an unavailable response for inaccessible IDs and invalid links. Limit link creation, previews and requests per account and source, cap outstanding requests and cool down repeated requests to the same person. Avoid revealing block status or offering account lookup by email. Link **Report** to the existing [abuse form](../landing/contact/index.html#report-abuse).

### C. Connect both apps

1. **Web.** Extend the [hash router](../web/src/routes.ts), [session flow](../web/src/session.ts) and [Settings](../web/src/settings.html) for Friends and a link such as `https://app.curbwatch.io/#settings/friends/<token>`. Capture the token in memory and promptly replace the URL with a clean route. Resume the preview after login or signup. On reload after losing the token, offer to reopen the original link. Never automatically send a request after sign-in.
2. **iPhone.** Add the same screens through [SettingsView](../ios/CurbWatch/Views/SettingsView.swift) and [MobileAPI](../ios/CurbWatch/Model/MobileAPI.swift). Render the same link as a QR on device, offer the share sheet, scan in app and accept pasted links. Validate the host, route and token before previewing. The system camera can open the web flow. Test direct app opening separately before promising it.
3. **Both.** Use **My friends**, **Received** and **Sent**. Show the request count on the Friends entry. Refresh after actions, on opening Friends, on foreground and on manual refresh. While waiting on the QR or request screen, poll briefly so the other person sees the change without having to leave the screen. Explain expiry, cancellation and connectivity errors. Support large text, screen readers, keyboard navigation and a camera-free path. Require a live session for social views. Clear views on logout, account switch and session expiry.
4. **Privacy.** Generate QR codes locally. Keep tokens out of server URLs, analytics, error reports, logs and persistent app storage. Apply [private, no-store](../backend/core/cache_policy.py) to all Friends responses including errors. Exclude them from service worker caches and offline write queues. Revalidate previously open pages before showing them again.

### First release checklist

Use synthetic accounts and fixtures. Run the same flows with iPhone sending to web and web sending to iPhone.

- [ ] A signed-out scan, link unfurl, preview, refresh or accidental tap creates no request. The sender chooses **Send** and the recipient chooses **Accept**.
- [ ] Jacob sends a request. Tony accepts once. Each list has exactly one entry with the same friendship date after reopening the app. A third account cannot read either list or act on the request.
- [ ] A stranger copies Tony's QR and requests first. Tony can still accept Jacob. The stranger gains no friendship or statistics, and the old link and all other requests from it stop working.
- [ ] Test self-add, duplicate taps, crossed requests, two simultaneous approvals, cancellation, decline, expiry, link rotation, block and removal during acceptance. Verify the final database state as well as both screens.
- [ ] Verify browser CSRF, wrong account in another tab, expired sessions, credential separation and logout. Inspect responses, caches and logs for private fields. Test camera denial and link paste.
- [ ] Run [Django tests and schema validation](../backend/test.sh), [web tests](../web/README.md#tests) and [iPhone tests](../ios/README.md#pull-request-checks). Update the [API guide](../backend/API.md) and [privacy page](../landing/privacy/index.html). Verify that signed-in users can open Friends on a standard installation before creating a profile.

## 2. Compare profiles and ticket stats

Add **What Jacob can see** to each friendship with a live preview. Let each person choose what to share when sending or accepting, or later on a friend's card. Start every category off, including for existing friendships. A pending choice only takes effect on acceptance. Accepting without sharing is valid. A change in one direction never changes the other person's choices.

| Choice | What it unlocks |
| --- | --- |
| Ticket counts | Tickets issued this month, this year and across the allowed history. |
| Fines | Total base fines issued and highest single fine. |
| Payments | Separately labeled reported payments where available. |
| Streaks | Current and longest observed ticket-free stretches. Explain that a streak may suggest when a ticket occurred. |
| Violation categories | Most common broad category and repeat counts, without raw descriptions. |
| Achievements and activity | Separate switches for badges and new events. Each also requires permission for the facts it reveals. |

Default to records issued since becoming friends. Offer **Include earlier history** with a preview before enabling it. Label the actual window, including when **All time** only covers part of the history. Allow the owner to select eligible monitored vehicles privately. New vehicles start excluded. Never share plates, vehicle IDs, ticket numbers, raw tickets, exact times or places, parking history, balances, contact details or other friends.

Add **Compare with me** for side-by-side figures over the same period. If Jacob shares counts only, Tony can see his ticket count and cannot infer his spending from an award, reaction, percentage or group total. Check permissions on the server for every read, calculation and queued delivery. Removing access must also remove derived rows and old feed items from future views. Refresh open views and discard stale responses. Explain that previously viewed or exported content cannot be recalled.

### Calculate the numbers once

- Use the owner's selected [monitored tickets](../backend/core/models.py) only. Exclude local garages and the [municipal leaderboards](../backend/core/leaderboards.py). Say “tickets on your selected vehicles” since monitoring does not establish who drove. Let owners exclude incorrect matches before sharing.
- Count a citation once by issuing jurisdiction and ticket number across selected enrollments. Use the city's issue date, independent of import and payment dates. Handle unknown dates separately. Define issued counts as historical issuances, including later dismissals. Explain that distinction beside totals.
- Keep money in integer cents. Use reported base fines for **Fines issued**. [NYC](../backend/core/providers/nyc_finance.py) may report payment amounts. [Syracuse](../backend/core/providers/syracuse_portal.py) can show charges on tickets marked paid in full separately. A [DC balance](../backend/core/providers/etims.py), zero balance or disappearance cannot establish payment. Never combine estimated charges and reported payments in one spending ranking.
- Track monitoring coverage and source delays. Show unknown or partial totals explicitly and exclude incomplete entries from affected rankings. Start streaks only at reliable coverage, suspend them across gaps and recalculate for late reports. Never award a perfect record solely because an account has no vehicles or a check failed.
- Recalculate after corrections, vehicle removal and sharing changes. Test a shared vehicle, duplicate imports, missing amounts, a late NYC release, a disappearing DC ticket and a Syracuse match the owner excludes.

## 3. Leaderboards, awards and badges

Start with **Friends → Leaderboard**. Include the viewer and eligible friends who opt into that board. Offer **This month**, **This year** and **All time**. Match coverage windows, share tied ranks and omit hidden participants before computing ranks, totals or percentages. Make the first positive challenge a ticket-free month.

| Board | Ranking |
| --- | --- |
| Biggest Taxpayer | Highest base fines issued. Offer **Most paid** separately for comparable reported payments. |
| Most Wanted | Most tickets issued. |
| Law Abiding Citizen | Longest observed ticket-free streak. |
| High Roller | Largest single fine. |
| Repeat Offender | Most tickets in one broad category. |
| Most Improved | Largest drop in count versus the same period last year, with coverage in both periods. |

Give monthly awards after allowing for late reports. Keep badges private until shared and let people equip one as a profile title. Start with **First Offense** (first ticket), **City Sponsor** ($500 in fines), **Municipal Investor** ($1,000), **Speedrun** (two tickets in one day), **Urban Legend** (365 days clean), **Inflation** (one fine over $100), **Tourist** (three cities, names hidden), **Reformed Citizen** (90 clean days after five tickets) and **Local Celebrity** (first on a year-end board). Require separate consent for badges that disclose additional facts such as multiple cities or same-day tickets.

## 4. Friends feed and reactions

Show new tickets, clean streaks, milestones, changes in rank and monthly awards. When Jacob shares both streaks and activity, his friends could see this update.

> Jacob just reached 90 days ticket-free. 🎉

Use the [monitoring worker](../backend/core/tasks.py) to distinguish a new event from initial history, retries and backfills. Publish only events after opt-in. Use a separate social feed with deduplicated events, a small reaction set (😂, 💀, 🫡, 😭, 🎉 or a parking ticket), undo, mute and report. Keep reactions visible only to the author and reactor. No comments or direct messages in the first version. Keep push optional and generic. Never include another friend in a rank-change message without permission from everyone named.

## 5. Private groups, challenges and Parking Buddy

- **Groups.** Invite existing friends to a named group. Show the roster and audience before joining. Require explicit group participation and separate metric choices. Joining never creates friendships or widens individual permissions. Hide blocked pairs and recompute results when membership or consent changes.
- **Challenges and rivalries.** Offer a group ticket-free month and a head-to-head streak race. Show the dates, rules and participants before both sides join. Handle ties, late data, leaving, missing coverage and cancelling. Share only the agreed progress.
- **Parking Buddy.** Share one timer's end time with one consenting friend. Offer a preset reminder, stop sharing and mute. Share no coordinates, block, plate or stay record. Expire the share at the deadline or earlier on departure, cancellation, removal or block. Require a fresh choice for the next stay. An extension needs an explicit update. Explain offline limitations.

## 6. CurbWatch Wrapped and the group receipt

Create a private annual receipt with ticket count, fines, reported payments where available, worst month, longest streak, common violation and awards. Add an optional group receipt, for example “Together we racked up $2,340 in fines this year.” Deduplicate shared citations across participants without identifying co-owners. Name a contributor or show their percentage only with separate permission.

Preview the exact image before export. Start with a personal receipt. For a group image, require everyone included to approve that version for external sharing, even for an aggregate that could reveal one friend's amount. Recheck approvals on export. If someone leaves or changes sharing, invalidate the draft and offer a personal version. Keep names and locations off by default.

**Release check for every social feature.** Test with three accounts and different permissions. Verify that turning a category off, unfriending or blocking removes all affected profile fields, rankings, awards, events, reactions, group results, timers and pending exports. Keep the original Friends list useful even when everyone shares zero statistics.
