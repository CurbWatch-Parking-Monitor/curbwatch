"""Count-only diagnostics for ticket parsers awaiting live verification."""

import logging
from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
from enum import StrEnum

import sentry_sdk
from django.core.cache import cache
from django.db import transaction

from .syracuse_portal import PortalError
from .ticket_agencies import BALTIMORE, PASSPORT

# Keep the shared worker context limited to a signal code. Never pass
# vehicle identifiers or account details to a parser.
REVIEW_CITIES = {
    "DC": "us-dc-washington",
    "NYC": "us-ny-new-york-city",
    "BUFFALO": "us-ny-buffalo",
    "MONTGOMERY": "us-md-montgomery-county",
    "BALTIMORE": BALTIMORE,
    **{agency.signal: code for code, agency in PASSPORT.items()},
}
# Remove a city from this set after verifying a consenting driver's result.
AWAITING_VERIFICATION = set(REVIEW_CITIES)
# Bump only when a changed parser needs a new positive sample.
PARSER_VERSION = dict.fromkeys(REVIEW_CITIES, 1)
_review_signal = ContextVar("ticket_review_signal", default=None)
SIGNALS = {
    "TICKET_PARSE_SUCCESS": (
        "info",
        "First positive ticket result parsed. Verify against an authorized sample.",
    ),
    "TICKET_PARSE_FAILED": (
        "error",
        "The source reported tickets but the parser could not verify the complete result.",
    ),
    "UNEXPECTED_RESPONSE": (
        "error",
        "The parser could not verify a ticket result or confirm an empty lookup.",
    ),
    "UNKNOWN_VIOLATION": (
        "warning",
        "Review the NYC parking filter. Some violation labels were missing or unrecognized.",
    ),
}


class Stage(StrEnum):
    RESPONSE = "response format"
    IDENTITY = "registration match"
    COUNT = "source count"
    LAYOUT = "table layout"
    PAGE = "page size"
    ROW = "ticket fields"
    TOTALS = "result totals"
    LABEL = "violation classification"
    COMPLETE = "complete"


@dataclass(slots=True)
class ParseCounts:
    stage: Stage = Stage.RESPONSE
    returned: int | None = None
    parsed: int = 0
    unknown: int = 0
    matched: bool = False
    visible_rows: bool = False

    @property
    def has_rows(self):
        # eTIMS may still show ticket rows after a change to its payment fields.
        return bool(self.returned or self.parsed or self.visible_rows)


# A state registration is a lead for requesting permission, never proof of a
# Colorado ticket. A one-time court lookup may use a plate from any state.
CO_ADDED = "CO_PLATE_ADDED"
SPRINGS_REVIEW = "COSPRINGS_LOOKUP_REVIEW"
COLORADO_REVIEW = {
    CO_ADDED: "Colorado · Latest registration",
    SPRINGS_REVIEW: "Colorado Springs · Court response needs review",
}


def colorado_review(vehicle, signal):
    """After commit, keep a local pointer and send only a fixed signal to staff."""
    if signal not in COLORADO_REVIEW or (signal == CO_ADDED and vehicle.state != "CO"):
        return
    ref = (vehicle.pk, vehicle.confirmed_at)

    def notify():
        # A new registration generates one event, regardless of the number of
        # city monitors. Repeated unverified court results are hourly at most.
        try:
            cache.set(review_key(signal), ref, timeout=86400)
            if signal == SPRINGS_REVIEW and not cache.add("ticket-parser:" + signal, 1, 3600):
                return
        except Exception:
            pass
        try:
            if sentry_sdk.is_initialized() and sentry_sdk.get_client().capture_event(
                {
                    "level": "warning",
                    "message": f"{signal} — Check the staff review filter. Get driver permission before testing.",
                    "fingerprint": [signal],
                    "tags": {"city": signal.partition("_")[0], "signal": signal},
                    "threads": {"values": []},
                }
            ):
                return
        except Exception:
            pass
        logging.getLogger(__name__).warning("%s", signal)

    transaction.on_commit(notify)


def review_key(signal: str):
    return f"ticket-parser-review:{signal}"


@contextmanager
def review_registration(vehicle):
    """Keep one local candidate per signal for up to 24 hours during validation.

    Scope this to a single synchronous lookup. Only a reported positive for
    a matching registration qualifies. Staff must still get the driver's
    permission before using it to test. A replacement registration changes
    confirmed_at, so the admin filter can reject a stale reference.
    """
    token = _review_signal.set("")
    try:
        yield
    finally:
        signal = _review_signal.get()
        _review_signal.reset(token)
        if signal and REVIEW_CITIES.get(signal.partition("_")[0]) == vehicle.city_id:
            try:
                cache.add(review_key(signal), (vehicle.pk, vehicle.confirmed_at), timeout=86400)
            except Exception:
                pass  # Local review is optional, including during cache outages.


def _report(city: str, signal: str, counts: ParseCounts):
    """Report counts without inheriting the worker's Sentry scope."""
    try:
        if not isinstance(counts.stage, Stage):
            return
        if any(type(n) is not int or n < 0 for n in (counts.parsed, counts.unknown)):
            return
        if counts.returned is not None and (
            type(counts.returned) is not int or counts.returned < 0
        ):
            return
        version = PARSER_VERSION[city]
        level, explanation = SIGNALS[signal]
        if city == "BUFFALO" and signal == "TICKET_PARSE_SUCCESS":
            # Flag the first live sample for review while Buffalo's fields are provisional.
            level = "error"
        code = f"{city}_{signal}"
        stage = counts.stage.value
        candidate = (
            counts.matched
            and counts.has_rows
            and city in AWAITING_VERIFICATION
            and _review_signal.get() is not None
        )
        ttl = None if signal == "TICKET_PARSE_SUCCESS" else 3600
        if not sentry_sdk.is_initialized():
            # Keep local verification available on installations without Sentry.
            # A later Sentry deployment should still receive its first sample.
            key = f"ticket-parser-log:{code}:v{version}:{counts.stage.name}"
            if candidate and cache.add(key, True, timeout=ttl):
                _review_signal.set(code)
                logging.getLogger(__name__).warning(
                    "%s returned=%s parsed=%s unknown=%s",
                    code,
                    counts.returned,
                    counts.parsed,
                    counts.unknown,
                )
            return
        client = sentry_sdk.get_client()
        key = f"ticket-parser:{client.options['environment']}:{code}:v{version}:{counts.stage.name}"
        # Claim across workers. A crash before capture must not suppress future samples.
        if not cache.add(key, True, timeout=60):
            return
        # Use the client directly. A scope can carry request data, task arguments,
        # breadcrumbs and user IDs even when the message itself is safe.
        event_id = client.capture_event(
            {
                "level": level,
                "message": f"{code} ({stage}) — {explanation}",
                "fingerprint": [code, str(version), stage],
                # Prevent the SDK from adding stack frames with parser locals.
                "threads": {"values": []},
                "tags": {
                    "city": city,
                    "signal": code,
                    "parser_version": str(version),
                    "stage": stage,
                },
                "extra": {
                    "returned": counts.returned,
                    "parsed": counts.parsed,
                    "unknown": counts.unknown,
                },
            }
        )
        if event_id:
            cache.set(key, True, timeout=ttl)
            if candidate:
                _review_signal.set(code)
    except Exception:
        # A cache or telemetry outage must never mask a parser error or lose a ticket.
        return


@contextmanager
def monitor_ticket_parse(city: str):
    """Observe one authorized lookup, after submission and before account reconciliation.

    Set stage before each validation, returned to the independent source count
    when available, parsed to the number of parking rows decoded, and unknown
    to unclassified NYC rows. Set matched only after verifying the registration
    for local review. Never pass a registration, raw response, violation text
    or exception to Sentry.

    A verified empty result or camera-only release is silent. Only a completed
    parse can mark the first positive for a city and parser version in the shared
    cache. Eviction can rearm it. Keep failure monitoring after verification.
    Invalid results must still reach the worker's retry path, even when Sentry
    is disabled. Transport failures and CAPTCHA retries belong outside this check.
    """
    counts = ParseCounts()
    try:
        yield counts
    except (PortalError, ValueError, TypeError, KeyError, AttributeError, IndexError):
        signal = "TICKET_PARSE_FAILED" if counts.has_rows else "UNEXPECTED_RESPONSE"
        _report(city, signal, counts)
        raise
    if counts.unknown:
        counts.stage = Stage.LABEL
        _report(city, "UNKNOWN_VIOLATION", counts)
    elif counts.parsed and city in AWAITING_VERIFICATION:
        counts.stage = Stage.COMPLETE
        _report(city, "TICKET_PARSE_SUCCESS", counts)
