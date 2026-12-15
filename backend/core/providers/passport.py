"""Read-only Passport RMC searches for enrolled vehicles and approved agencies."""

import json
import re
from datetime import date
from http.client import HTTPException, HTTPSConnection
from urllib.parse import urlencode, urlsplit

from django.conf import settings
from django.core.cache import cache

from .montgomery_portal import STATES, valid_plate
from .syracuse_portal import PortalError
from .ticket_agencies import PASSPORT
from .ticket_diagnostics import Stage, monitor_ticket_parse

SEARCH = "/rmcapi/api/violation_index.php/searchviolation"
INDEX = "/rmcapi/api/index.php/"
EMPTY = {"status": 404, "errorcode": 10, "reason": "Violation not found", "data": []}
MAX_BYTES = 8 * 1024 * 1024


def get_json(agency, path, params):
    # This GET contains the plate. Keep the query out of HTTP client logs,
    # exceptions, traces and redirects. Never replay browser headers or cookies.
    conn = HTTPSConnection(urlsplit(agency.origin).hostname, timeout=25)
    try:
        conn.request(
            "GET",
            path + "?" + urlencode(params),
            headers={
                "Accept": "application/json",
                "User-Agent": "CurbWatch/0.1 (ticket monitoring)",
            },
        )
        response = conn.getresponse()
        if response.status != 200:
            raise PortalError("Passport service unavailable")
        raw = response.read(MAX_BYTES + 1)
        if len(raw) > MAX_BYTES:
            raise PortalError("Passport response exceeded size limit")
        return json.loads(raw)
    except (HTTPException, OSError, ValueError, RecursionError):
        raise PortalError("Unavailable or invalid Passport response") from None
    finally:
        conn.close()


def identifier(value):
    if not re.fullmatch(r"[1-9][0-9]{0,9}", str(value)):
        raise PortalError("Invalid Passport identifier")
    return str(value)


def field(row, name):
    # The form uses compact keys. Settings can use snake case.
    return row.get(name, row.get(name.replace("_", "")))


def routing(agency, state):
    """Resolve operator and registration state on this tenant only, before sending a plate."""
    key = f"passport-routing:v1:{agency.tenant}:{agency.operator}:{state}"
    cached = cache.get(key)
    if cached:
        return cached
    data = get_json(agency, INDEX + "getoperatorsettings", {"omsessiondata": ""})
    if (
        not isinstance(data, dict)
        or data.get("status", 200) != 200
        or not isinstance(data.get("data"), dict)
    ):
        raise PortalError("Missing Passport operator settings")
    operator = identifier(data["data"].get("operator_id"))
    if agency.operator and operator != agency.operator:
        raise PortalError("Unexpected Passport operator")
    result = get_json(
        agency,
        INDEX + "getstates",
        {"operatorid": operator, "basesite": agency.origin + "/", "omsessiondata": ""},
    )
    states = (
        result.get("data")
        if isinstance(result, dict) and result.get("status", 200) == 200
        else None
    )
    if not isinstance(states, list) or not all(isinstance(item, dict) for item in states):
        raise PortalError("Missing Passport state options")
    matches = [
        identifier(field(item, "state_id"))
        for item in states
        if state in (field(item, "state_code"), field(item, "state_abbr"), item.get("abbreviation"))
    ]
    if len(matches) != 1:
        raise PortalError("Unverified Passport registration state")
    route = operator, matches[0]
    cache.set(key, route, timeout=3600)
    return route


def tickets(payload, agency, operator, state_id, plate):
    """Only the empty response is captured. Reject partial or unverified positives."""
    with monitor_ticket_parse(agency.signal) as counts:
        if payload == EMPTY:
            return []
        if not isinstance(payload, dict):
            raise PortalError("Invalid Passport response")
        data = payload.get("data")
        group = data if isinstance(data, dict) else payload
        rows = data if isinstance(data, list) else group.get("violations")
        counts.visible_rows = bool(data)
        if isinstance(rows, list) and rows:
            counts.returned = len(rows)
        if (
            payload.get("status") != 200
            or payload.get("errorcode") not in (None, 0)
            or not isinstance(rows, list)
            or not rows
        ):
            raise PortalError("Unverified Passport result")
        counts.stage = Stage.IDENTITY
        for row in rows:
            if not isinstance(row, dict) or (
                str(field(row, "operator_id")) != operator
                or str(field(row, "state_id")) != state_id
                or row.get("lpn") != plate
            ):
                raise PortalError("Passport registration mismatch")
        counts.matched = True
        counts.stage = Stage.COUNT
        envelopes = (payload,) if payload is group else (payload, group)
        totals = [
            part[k] for part in envelopes for k in ("total", "count", "total_count") if k in part
        ]
        if not totals or any(type(n) is not int or n != len(rows) for n in totals):
            raise PortalError("Unverified Passport ticket count")
        if any(
            part.get(k)
            for part in envelopes
            for k in ("next", "has_more", "next_page", "pagination")
        ):
            raise PortalError("Incomplete Passport list")
        counts.stage = Stage.ROW
        result = {}
        for row in rows:
            number = field(row, "violation_number")
            if (
                not isinstance(number, str)
                or not re.fullmatch(r"[A-Za-z0-9-]{1,80}", number)
                or number in result
            ):
                raise PortalError("Invalid or repeated Passport ticket")
            # Do not infer dollar units or date/time formats from an empty capture.
            balance = row.get("balance_cents")
            if type(balance) is not int or balance < 0:
                raise PortalError("Unverified Passport balance")
            try:
                issued = date.fromisoformat(row["issued_on"]).isoformat()
            except (KeyError, TypeError, ValueError):
                raise PortalError("Unverified Passport ticket date") from None
            description = row.get("description")
            if not isinstance(description, str) or not description.strip():
                raise PortalError("Missing Passport description")
            result[number] = dict(
                ticket_number=number,
                issued_on=issued,
                issued_at=None,
                time_source="date_only",
                description=description.strip(),
                balance_cents=balance,
                status="Open",
            )
            counts.parsed = len(result)
        return list(result.values())


def check(plate, state, *, city):
    if city not in PASSPORT or city not in settings.PASSPORT_ENABLED_CITIES:
        raise PortalError("Passport monitoring disabled for this city")
    if not valid_plate(plate) or state not in STATES:
        raise PortalError("Invalid Passport registration")
    agency = PASSPORT[city]
    operator, state_id = routing(agency, state)
    params = {
        "operatorid": operator,
        "violationnumber": "",
        "stateid": state_id,
        "lpn": plate,
        "vin": "",
        "plate_type_id": "",
        "devicenumber": "",
        "payment_plan_id": "",
        "immobilization_id": "",
        "single_violation": "0",
        "omsessiondata": "",
    }
    return tickets(get_json(agency, SEARCH, params), agency, operator, state_id, plate)
