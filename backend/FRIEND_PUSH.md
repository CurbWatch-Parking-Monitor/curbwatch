# Friends activity alerts

Use the [private Friends API](FRIENDS.md) with a signed-in session. Register the current phone with `PUT /api/v1/devices/current/` or the current browser with `PUT /api/v1/web/push/` first. Registration alone never subscribes someone to social activity.

| Request relative to the Friends root | Result |
| --- | --- |
| `GET feed/push/` | Check this session's registration with `{"subscribed":true}` or `{"subscribed":false}`. |
| `POST feed/push/` | After the user requests alerts, send an empty JSON object. A 204 confirms the subscription. A 409 with `device_required` means this session needs a supported device registration. |
| `DELETE feed/push/` | Withdraw consent for this registration. Returns 204. Vehicle notifications and other devices are unaffected. |

Each device needs separate consent. A different session, device token or push subscription requires a fresh choice. The API accepts no target device, user ID or message text. Browser requests require the owner header and writes require the CSRF token.

Only new activity can trigger a generic **CurbWatch** notification saying “You have a new Friends update.” A notification contains no names, vehicles, tickets or amounts. Open the signed-in Friends feed and request fresh data when the notification is tapped. The server checks the device, session, subscription, mute state, relationship, sharing permissions and current event visibility again before sending. Unsubscribing never recalls an alert already delivered to a push provider.
