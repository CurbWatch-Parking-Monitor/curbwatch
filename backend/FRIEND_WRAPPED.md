# CurbWatch Wrapped

Use the [Friends API](FRIENDS.md) with the same signed-in account, CSRF protection and browser owner header. All routes below are relative to the native or browser Friends root. The year is a calendar year from 1900 through the current year. A current-year preview ends today in Eastern time. Citation dates follow the issuing city.

## Personal receipt

1. Fetch `GET wrapped/2025/`. Read the inclusive `start` and `end`, the accessible `summary`, the exact image in `svg` and the current account's opaque `version`.
2. Render the UTF-8 SVG as an image. Keep it in memory and clear it on account change or sign-out. Use a blob URL or native image viewer. Avoid inserting markup into a page.
3. On **Export**, send `POST wrapped/2025/export/` with `{"version":"<my preview token>"}`. Success returns the preview bytes as an `image/svg+xml` attachment. Errors use JSON. Display the share sheet only after a successful response.

The summary counts citations on the owner's selected monitored vehicles, including later dismissals. It contains `tickets`, `fines_cents`, `payments_cents`, `worst_month` (1–12, earliest tie), `longest_streak_days`, `common_category` and `awards`. Payments are reported amounts, never inferred from balances or paid status. A null value means unavailable. If `partial` is true, describe the figures as incomplete. A zero count by itself cannot establish a clean year. Awards reflect current permissions, corrected data and the reporting grace period.

## Group receipt

Open the group and display its current roster. Set the receipt base path to `groups/{group_id}/wrapped/2025/`. Every joined member must be an active friend of every other contributor. Each shared total requires that metric in everyone's group choices and in both directions of every friendship. Use the common history window, starting the day after joining or accepting whenever earlier history is private. A pending invitation confers no access.

| Request at the receipt base | Result |
| --- | --- |
| `GET` | Review the shared image, `summary`, `version`, `approvals`, `required`, `approved_by_me` and the viewer's attribution choices. |
| `PUT attribution/` | Send `{"version":"<my preview token>","show_handle":true,"show_percentage":false}` to choose your own attribution. The updated preview supersedes previous approvals. |
| `DELETE attribution/` | Withdraw your handle and percentage. Returns 204. |
| `POST approval/` | Send `{"version":"<my preview token>"}` after explicitly approving this image for external sharing. Returns 204. Each member must fetch their own token. |
| `DELETE approval/` | Withdraw your export approval. Returns 204. |
| `POST export/` | Send `{"version":"<my preview token>"}`. Anyone in the group can retrieve the exact SVG after everyone approves. |

The group image omits group names, locations, ticket identifiers and vehicle information. Handles and percentages each require a separate choice by that contributor. Percentages require a positive shared ticket count. Each citation counts once per issuer and number. The receipt omits all percentages if any citation appears for multiple contributors. Otherwise percentages round to one decimal place. Contributor rows are sorted solely by the values people chose to publish. Conflicting amounts are omitted from the affected total and mark the summary partial.

The API rebuilds the image from live data. Never reuse a token across people, versions or years. A 409 with `approval_required` means someone still needs to approve. For `receipt_changed`, discard the image and fetch a new preview. For `receipt_unavailable` or a 404, clear the group preview and offer the personal receipt. Membership or permission changes invalidate earlier approvals. A joined member can withdraw their own approval or attribution even while another member is inactive. Withdrawing approval prevents new exports, but cannot recall a saved copy or screenshot.
