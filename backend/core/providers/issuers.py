"""Source-reported ticket identifiers, kept separate from client-visible details."""

import re

ALIASES = {
    "badge_number": ("badge_number", "badge_no", "badge", "badgenumber", "badgeNumber"),
    "officer_id": (
        "officer_id",
        "officerid",
        "officerId",
        "officer_identifier",
        "officer_number",
        "officer_no",
    ),
}
SOURCE_KEYS = frozenset(
    variant for aliases in ALIASES.values() for key in aliases for variant in (key, key.upper())
)
TOKEN = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}")


def identifier(value):
    # Preserve source formatting. Never parse a name, narrative, agency or precinct.
    if type(value) not in (str, int):
        return None
    text = str(value).strip()
    if not TOKEN.fullmatch(text) or not text.strip("0"):
        return None
    if text.upper() in {"NA", "NONE", "NULL", "UNKNOWN", "REDACTED", "UNAVAILABLE"}:
        return None
    return text


def officer_fields(raw):
    """Read explicit portal and ArcGIS keys, omitting values that aren't supplied."""
    if SOURCE_KEYS.isdisjoint(raw):
        return {}
    fields = {}
    for field, aliases in ALIASES.items():
        for key in aliases:
            value = identifier(raw.get(key, raw.get(key.upper())))
            if value is not None:
                fields[field] = value
                break
    return fields


def ticket_details(row):
    # The same normalized row can be reconciled for multiple accounts.
    return {key: value for key, value in row.items() if key not in SOURCE_KEYS}
