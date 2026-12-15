"""Read Buffalo citations over HTTP with a fresh PayIt guest session per lookup."""

import json
import re
import time
from datetime import datetime
from decimal import Decimal

import httpx
from django.conf import settings

from .buffalo import CODE as CODE
from .nyc_finance import STATES, valid_plate
from .syracuse_portal import PortalError
from .ticket_diagnostics import Stage, monitor_ticket_parse

APP_NAME = "payitgov_buffalony"
ORIGIN = "https://buffalo-ny-payments.mobilgov.com"
GUEST = "https://8443-app.mobilgov.com/accounts/guest"
# This is the identifier of the saved plate query, shared by the URL and response.
QUERY_ID = "6b11cb4e61e1e2e75a717733"
QUERY = "https://service-api.payitgov.com/v1/api/graphql-gateway-proxy/query/" + QUERY_ID


class PositiveResultError(PortalError):
    """A matching registration has citations but the rows could not be verified."""


def guest_token(client: httpx.Client) -> str:
    response = client.post(GUEST, json={"appName": APP_NAME, "signUpOrigin": "web"})
    if response.status_code != 200:
        raise PortalError("Buffalo guest session unavailable")
    try:
        session = response.json()
    except ValueError:
        raise PortalError("Invalid Buffalo guest response") from None
    if not isinstance(session, dict):
        raise PortalError("Invalid Buffalo guest response")
    token = session.get("token")
    # PayIt returns expireDate as a Unix timestamp in milliseconds.
    expires = session.get("expireDate")
    if (
        not isinstance(token, str)
        or not re.fullmatch(r"[!-~]+", token)
        or not isinstance(expires, (int, float))
        or not time.time() * 1000 < expires < float("inf")
    ):
        raise PortalError("Invalid or expired Buffalo guest session")
    return token


def matches(variables, plate, state):
    if not isinstance(variables, dict) or set(variables) != {"licensePlate", "licenseState"}:
        return False
    value = variables["licensePlate"]
    return (
        isinstance(value, str)
        and value.isascii()
        and value.upper() == plate
        and variables["licenseState"] == state
    )


def parse_ticket(row):
    """Provisional positive fields. Only an empty citations array has been observed."""
    if not isinstance(row, dict):
        raise PositiveResultError("Invalid Buffalo citation")
    fields = ("citationNumber", "issueDate", "violationDescription", "status", "balanceDue")
    if not all(isinstance(row.get(key), str) and row[key].strip() for key in fields):
        raise PositiveResultError("Missing Buffalo ticket details")
    number, issued, description, status, balance = (row[key].strip() for key in fields)
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]{0,79}", number):
        raise PositiveResultError("Invalid Buffalo ticket number")
    if not re.fullmatch(r"\$(?:\d+|\d{1,3}(?:,\d{3})+)\.\d{2}", balance):
        raise PositiveResultError("Invalid Buffalo ticket balance")
    try:
        day = datetime.strptime(issued, "%m/%d/%Y").date()
    except ValueError:
        raise PositiveResultError("Invalid Buffalo issue date") from None
    return {
        "ticket_number": number,
        "issued_on": day.isoformat(),
        "issued_at": None,
        "time_source": "date_only",
        "description": description,
        "status": status,
        "balance_cents": int(Decimal(balance[1:].replace(",", "")) * 100),
    }


def read_results(raw, plate, state):
    """Match the query and echoed registration before considering even an empty result."""
    with monitor_ticket_parse("BUFFALO") as counts:
        try:
            payload = json.loads(raw)
        except (TypeError, ValueError):
            raise PortalError("Invalid Buffalo response") from None
        if not isinstance(payload, dict) or payload.get("queryId") != QUERY_ID:
            raise PortalError("Unexpected Buffalo query")
        counts.stage = Stage.IDENTITY
        if not matches(payload.get("variables"), plate, state):
            raise PortalError("Unverified Buffalo registration")
        counts.stage = Stage.COUNT
        try:
            response = payload["response"]
            parking = response["data"]["IntegrationQuery"]["BuffaloNyParkingQuery"]
            rows = parking["citations"]
        except (KeyError, TypeError):
            raise PortalError("Missing Buffalo citations") from None
        if not isinstance(rows, list):
            raise PortalError("Invalid Buffalo citations")
        counts.returned = len(rows)
        if (
            payload.get("errors")
            or response.get("errors")
            or payload.get("error")
            or response.get("error")
            or set(parking) != {"citations"}
            or response.get("hasNext")
        ):
            raise PortalError("Incomplete Buffalo response")
        counts.stage = Stage.IDENTITY
        for row in rows:
            if isinstance(row, dict) and not matches(
                {
                    "licensePlate": row.get("licensePlate", plate),
                    "licenseState": row.get("licenseState", state),
                },
                plate,
                state,
            ):
                raise PortalError("Conflicting Buffalo citation registration")
        # Flag a matching positive even if the individual fields are unfamiliar.
        counts.matched = True
        counts.stage = Stage.ROW
        tickets = []
        for row in rows:
            ticket = parse_ticket(row)
            tickets.append(ticket)
            counts.parsed += 1
        counts.stage = Stage.TOTALS
        if len({t["ticket_number"] for t in tickets}) != counts.returned:
            raise PositiveResultError("Duplicate Buffalo results")
        return tickets


def check(plate: str, state: str):
    if (
        not isinstance(plate, str)
        or not valid_plate(plate)
        or not isinstance(state, str)
        or state not in STATES
    ):
        raise PortalError("Buffalo requires a plate and registration state")
    if not settings.ENABLE_CHECKS:
        raise PortalError("Ticket checks disabled")
    try:
        with httpx.Client(
            timeout=20,
            follow_redirects=False,
            headers={
                "User-Agent": "CurbWatch/0.1 (self-hosted ticket monitor)",
                "PayIt-AppName": APP_NAME,
                "PayIt-Platform": "web",
                "X-PayIt-Language": "en",
                "Origin": ORIGIN,
                "Referer": ORIGIN + "/",
            },
        ) as client:
            # Only the saved plate query receives the token, verbatim.
            token = guest_token(client)
            response = client.post(
                QUERY,
                headers={"Authorization": token},
                json={"variables": {"licensePlate": plate, "licenseState": state}},
            )
    except httpx.HTTPError:
        raise PortalError("Buffalo ticket portal unavailable") from None
    if response.status_code != 200:
        raise PortalError("Buffalo query unavailable")
    return read_results(response.content, plate, state)
