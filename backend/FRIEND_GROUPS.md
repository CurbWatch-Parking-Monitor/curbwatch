# Private groups, challenges and Parking Buddy

Use either signed-in [Friends](FRIENDS.md) route prefix. Send JSON, keep trailing slashes and refresh lists after mutations. A 404 means the item is unavailable to this account. Clear it from view. Never queue an invitation, confirmation or sharing change for offline replay.

## Groups

1. A profile holder creates a named group with `POST groups/` and `{"name":"Carpool","metrics":["counts"],"history":false}`. The creator is the owner and first member.
2. The owner invites an accepted friend with `POST groups/{id}/invitations/` and `{"connection_id":"<friendship UUID>"}`. Groups hold up to 20 people, including open invitations. Each invitation expires after seven days.
3. Use paginated `GET groups/` and `GET groups/{id}/` to show the name, owner, joined members, your choices and your state (`invited`, `joined` or `owner`). Only the owner sees outstanding invitations. Show invitees the audience before joining. Group members and future invitees can see the social identities of members. Blocked pairs do not see one another.
4. On explicit confirmation, `POST groups/{id}/join/` with `{"audience":"<value from the preview>","metrics":["counts"],"history":false}`. On 409 `audience_changed`, show a new preview and ask again. Membership creates no friendship and grants no access to another person's profile stats.
5. Replace your own group choices with `PUT groups/{id}/metrics/` and `{"metrics":[],"history":false}`. Choices are separate per group. Metrics can include `counts`, `fines`, `payments`, `streaks`, `categories` and `badges`. Omitted choices mean no metrics or earlier history. Each comparison still checks the individual grants. Changes invalidate prior group receipt approvals.
6. `DELETE groups/{id}/` declines an invitation, leaves a group or, for the owner, dissolves the group. Confirm dissolution explicitly in the client. Owners can remove a member or revoke an invitation with `DELETE groups/{id}/members/{member_id}/` using the card's membership UUID. Unfriending the owner ends membership. Joining again requires a new invitation.

## Challenges

Use the first of an upcoming month for a group ticket-free month. Choose any upcoming date for a 30-day head-to-head streak race. Start dates must fall within the next 90 days. Dates are inclusive in America/New_York.

| Action | Contract |
| --- | --- |
| Invite the joined group | The owner sends `POST challenges/` with `{"group_id":"<group UUID>","start":"YYYY-MM-01"}`. Later members do not enter an existing contest. |
| Invite a rival | Send `POST challenges/` with `{"connection_id":"<friendship UUID>","start":"YYYY-MM-DD"}`. |
| Review | Paginated `GET challenges/` and `GET challenges/{id}/` include dates, rules and participants. Only detail includes progress. |
| Participate | Each person, including the organizer, sends `POST challenges/{id}/join/` with `{"audience":"<reviewed audience>"}` before the start date. If the audience changed, review again. |
| Stop | `DELETE challenges/{id}/` declines or leaves a group contest. The organizer cancels for everyone. Either rival can end a race. |

A ticket-free month uses group `counts` and each participant's individual count grants. A race needs reciprocal `streaks` permission. Progress requires at least two eligible participants, including the viewer. The result exposes only `ticket_free` or `longest_days`, plus rank and chosen identity. Ties share rank. An unknown result is null and stays unranked. Results are recalculated even after the end date to account for late tickets and corrections. Never infer a clean record from missing data.

## Parking Buddy

The driver chooses one friend for a synced, active stay. Show the end time before sending `POST buddy/` with `{"connection_id":"<friendship UUID>","stay_id":"<own stay client_id>","ends_at":"<saved start plus hours, ISO 8601>"}`. A mismatched deadline or an existing share returns 409. Refresh the stay and confirm any change with the driver.

- Paginated `GET buddy/` lists invitations and active timers. Pending buddies see the driver's social identity without a deadline. Responses omit the stay ID, coordinates, parking details and plate.
- Only the buddy accepts with `POST buddy/{id}/accept/` and `{"minutes":10}`. Choices are 5, 10, 15, 30, 60 or null for muted. Use `PUT buddy/{id}/reminder/` with the same body to change the preset or mute. Only the buddy sees `remind_at`.
- Either person stops sharing or declines with `DELETE buddy/{id}/`. Departure, replacement, expiry, an extension or the end of the friendship revokes the share. A new stay or changed deadline needs a fresh invitation and acceptance.
- The client schedules a local reminder only for a future `remind_at`. Cancel it on mute, removal, expiry, sign-out or account change. Recheck on foreground. Offline devices may miss a cancellation or departure until they reconnect. Tell both people that a scheduled reminder can still fire while offline.
