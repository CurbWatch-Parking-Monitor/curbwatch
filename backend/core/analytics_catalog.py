"""Private Scalar documentation only. No event collection or access to user records."""

import json
from functools import cache

from django.conf import settings
from django.urls import reverse

# A retained row can support a query today. Transitions only become historical
# events once the indicated producer records them. Counters have no actor.
BACKEND = {
    "record": {
        "account_created": (
            "User.date_joined",
            "Count consumer signups. Capture transport at signup.",
        ),
        "parking_started": (
            "Stay.start",
            "One synced stay per account and client ID. Use the start time, including late sync.",
        ),
        "departure_reported": (
            "Stay.left_at",
            "First explicit departure, even if present on initial sync. Never infer it from expiry.",
        ),
        "notification_read": (
            "Notification.read_at",
            "First inbox read per row. A read cannot prove a push tap.",
        ),
        "friend_request_sent": (
            "Friendship.created_at",
            "One created request. Capture it before dismissal or expiry removes it.",
        ),
        "friend_request_accepted": (
            "Friendship.accepted_at",
            "First acceptance only. Removed friendships disappear from history.",
        ),
    },
    "transition": {
        "parking_extended": (
            "Stays.post",
            "Count an existing active stay only when hours increase. The extend flag alone is insufficient.",
        ),
        "registration_started": (
            "Vehicle creation",
            "Count the first city for an account and registration. One garage save can add several cities.",
        ),
        "registration_stopped": (
            "Vehicle deletion",
            "Count the last city removed for the registration. Local garage removal is separate.",
        ),
        "enrollment_failed": (
            "Vehicle and garage POST",
            "Classify rejected requests by validation, capacity, limit or provider availability. Exclude offline failures.",
        ),
        "monitoring_alerts_changed": (
            "set_notifications",
            "One actual mute or unmute per registration across all cities.",
        ),
        "check_finished": (
            "refresh_group and save_check",
            "One outcome per enrollment and claim. Separate baseline, scheduled, developer, staff and skipped checks.",
        ),
        "ticket_detected": (
            "reconcile",
            "Count new rows after baseline. Ignore initial history, repeated rows and the preview limit.",
        ),
        "ticket_changed": (
            "reconcile",
            "Count changes to existing ticket details once. Exclude metadata-only corrections.",
        ),
        "push_registration_changed": (
            "Device and Subscription",
            "Capture registration or removal for this session. A token refresh is not a permission prompt.",
        ),
        "web_reminder_scheduled": (
            "Reminders.put",
            "Count new or changed reminder slots only. Ignore identical schedule replacements.",
        ),
        "alert_finished": (
            "flush_deliveries and flush_reminders",
            "One terminal ticket or reminder outcome per channel and job. Provider acceptance cannot prove receipt.",
        ),
    },
    "counter": {
        "signup_redirected": (
            "open_app",
            "Count signup redirects. A redirect does not establish a completed signup.",
        ),
        "signup_submitted": (
            "Signup.post",
            "Count submitted forms by transport and outcome. Exclude form fields and specific errors.",
        ),
        "nearby_resolved": (
            "Nearby.post",
            "Count covered or empty responses. Native lookups can be anonymous. Exclude coordinates.",
        ),
        "api_responded": (
            "request_metrics",
            "Count responses by status class. Exclude raw paths, queries and bodies.",
        ),
    },
}


@cache
def client_schema():
    path = settings.BASE_DIR.parent / "docs" / "analytics" / "events-v1.schema.json"
    return json.loads(path.read_text(encoding="utf-8"))


def catalog():
    event = client_schema()["$defs"]["event"]
    clients = {}
    for branch in event["oneOf"]:
        fields = branch["properties"]
        clients[fields["event_name"]["const"]] = {
            "trigger": branch["description"],
            "fields": list(fields["event_data"]["properties"]),
        }
    return {
        "version": event["properties"]["event_version"]["const"],
        "status": "client_ingestion",
        "client_schema": reverse("staff-analytics-schema"),
        "client": clients,
        "backend": {
            name: {"basis": basis, "source": source, "trigger": trigger}
            for basis, events in BACKEND.items()
            for name, (source, trigger) in events.items()
        },
    }


def event_section(name, entry, detail):
    # Scalar strips paired underscores from sidebar headings. Keep the exact
    # wire name in inline code and use a readable label for navigation.
    title = name.replace("_", " ").capitalize().replace("Pwa ", "PWA ").replace("Api ", "API ")
    return ["", f"## {title}", "", f"`{name}` · {entry['trigger']}", "", detail]


def markdown(events):
    client = events["client"]
    backend = events["backend"]
    lines = [
        f"**Version {events['version']}.** {len(client)} client events and "
        f"{len(backend)} backend definitions. Only client events can be submitted.",
        "",
        "POST to `/api/v1/analytics/events/` with a native bearer session or "
        "`/api/v1/web/analytics/events/` with the browser session, CSRF token and owner header.",
        "",
        "Django owns saved stays, enrollments, checks and delivery outcomes. "
        "Apps supply interactions that only the device can observe.",
        "",
        "[Client events](#description/client-events) · "
        "[Request example](#description/request-example) · "
        f"[JSON Schema]({events['client_schema']})",
        "",
        "[Records](#description/backend-records) · "
        "[Transitions](#description/backend-transitions) · "
        "[Counters](#description/backend-counters)",
        "",
        "Use only authorized data. Never include plates, coordinates, search text, "
        "record identifiers, credentials or raw error messages. Local-only parking stays local.",
    ]
    for basis, title, note in (
        (
            "record",
            "Backend records",
            "Derive from retained rows. Deletion limits historical coverage.",
        ),
        (
            "transition",
            "Backend transitions",
            "Capture once when the operation completes. Current state alone cannot recover the history.",
        ),
        (
            "counter",
            "Backend counters",
            "Aggregate totals only. Never attach a visitor or account identifier.",
        ),
    ):
        lines.extend(["", f"# {title}", "", note + " No client event needed."])
        for name, entry in backend.items():
            if entry["basis"] == basis:
                lines.extend(event_section(name, entry, f"Source · `{entry['source']}`"))

    lines.extend(
        [
            "",
            "# Client events",
            "",
            f"The [client JSON Schema]({events['client_schema']}) covers one event or a batch of up to "
            "25. Each entry lists all required `event_data` fields. Extra fields are rejected.",
        ]
    )
    for name, entry in client.items():
        fields = ", ".join(f"`{key}`" for key in entry["fields"]) or "`{}`"
        lines.extend(event_section(name, entry, f"Event data · {fields}"))
    lines.extend(
        [
            "",
            "# Request example",
            "",
            "Use random analytics IDs and a UTC minute. Preserve the same IDs and sequence when retrying.",
            "",
            "```json",
            json.dumps(client_schema()["examples"][0], indent=2),
            "```",
        ]
    )
    return "\n".join(lines)


def reference():
    # A documentation-only Scalar page. Never advertise unimplemented API routes.
    events = catalog()
    return {
        "openapi": "3.0.3",
        "info": {
            "title": "Analytics events",
            "version": str(events["version"]),
            "description": markdown(events),
        },
        "paths": {},
        "x-curbwatch-analytics": events,
    }
