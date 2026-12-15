"""Read-only NYC Department of Finance checks for an authorized enrollment."""

import re
from datetime import UTC, datetime
from decimal import Decimal, InvalidOperation

from django.core.cache import cache

from . import nyc_source
from .new_york_city import ZONE
from .ticket_diagnostics import Stage, monitor_ticket_parse

DATASET = "nc67-uf89"
PAGE = 250
LICENSE_TYPES = (
    "PAS",
    "COM",
    "OMT",
    "OMS",
    "SRF",
    "APP",
    "MOT",
    "ORG",
    "IRP",
    "TRC",
    "LMB",
    "OMR",
    "CMB",
    "MED",
    "SPO",
    "PSD",
    "OML",
)
STATES = frozenset(
    (
        "AL AK AZ AR CA CO CT DE DC FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS "
        "MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY AS GU MP PR VI"
    ).split()
)
FIELDS = (
    "plate,state,license_type,summons_number,issue_date,violation_time,violation,"
    "fine_amount,penalty_amount,interest_amount,payment_amount,amount_due,violation_status,county"
)
# Finance publishes descriptions, not the numeric codes in the issuance files.
# Unknown labels never enter parking alerts.
PARKING = re.compile(
    r"^(?:NO (?:PARKING|STANDING|STOPPING)|FIRE HYDRANT|DOUBLE PARKING|"
    r"(?:INSP|REG)\.? STICKER|(?:EXPIRED|BROKEN) (?:MUNI )?METER|"
    r"FAIL(?:URE)? TO (?:DSPLY|DISP\.?|DISPLAY) (?:MUNI )?METER|"
    r"FRONT OR BACK PLATE MISSING|PARKED |PARKING |SIDEWALK|CROSSWALK|"
    r"OVERTIME (?:PKG|PARKING)|OBSTRUCTING DRIVEWAY|PEDESTRIAN RAMP|"
    r"EXPIRED MUNI MTR|NGHT PKG ON RESID STR|ANGLE PARKING|BEYOND MARKED SPACE|"
    r"BIKE LANE$|SAFETY ZONE$|STORAGE-3HR COMMERCIAL$)"
)


def valid_plate(plate):
    return (
        bool(re.fullmatch("[A-Z0-9]{1,10}", plate))
        and plate not in {"UNKNOWN", "NOPLATE", "NONE", "BLANK", "NPLATE", "NULL", "NOID"}
        and bool(plate.strip("0"))
    )


def release_time():
    # One metadata check per half-hour across all enrollment jobs.
    key = "nyc:finance:release"
    value = cache.get(key)
    if value is None:
        value = nyc_source.metadata(DATASET)
        if type(value) is not int or value <= 0:
            raise ValueError("Missing NYC release")
        cache.set(key, value, 1800)
    return datetime.fromtimestamp(value, UTC)


def cents(value):
    if value in (None, ""):
        return None
    try:
        amount = Decimal(str(value)) * 100
        if not amount.is_finite() or amount != amount.to_integral_value() or abs(amount) > 10**10:
            raise ValueError("Invalid NYC amount")
        return int(amount)
    except InvalidOperation:
        raise ValueError("Invalid NYC amount") from None


def is_camera(text):
    return any(
        word in text for word in ("CAMERA", "PHTO", "PHOTO", "MOBILE BUS", "MTA", "RED LIGHT")
    )


def normalize(row):
    text = (row.get("violation") or "").strip().upper()
    if not PARKING.match(text) or is_camera(text):
        return None
    due = cents(row.get("amount_due"))
    status = (row.get("violation_status") or "").strip()
    if not status:
        status = (
            "Balance unavailable" if due is None else "Outstanding" if due > 0 else "No balance due"
        )
    issued = None
    date_text = row.get("issue_date") or ""
    try:
        day = datetime.strptime(date_text, "%m/%d/%Y").date()
    except ValueError:
        day = None
    clock = (row.get("violation_time") or "").replace(":", "")
    if day and re.fullmatch(r"\d{3,4}[AP]", clock):
        try:
            issued = (
                datetime.strptime(day.isoformat() + " " + clock + "M", "%Y-%m-%d %I%M%p")
                .replace(tzinfo=ZONE)
                .isoformat()
            )
        except ValueError:
            pass
    return dict(
        ticket_number=str(row["summons_number"]),
        description=text,
        issued_at=issued,
        issue_day=day.isoformat() if day else None,
        time_source="ticket_issue_date" if issued else "unknown",
        location_name=row.get("county") or "",
        status=status,
        status_id=None,
        balance_cents=due,
        fine_cents=cents(row.get("fine_amount")),
        penalty_cents=cents(row.get("penalty_amount")),
        interest_cents=cents(row.get("interest_amount")),
        paid_cents=cents(row.get("payment_amount")),
    )


def check(plate, *, state, license_type):
    if not valid_plate(plate) or state not in STATES or license_type not in LICENSE_TYPES:
        raise ValueError("Invalid NYC registration")
    identity = dict(plate=plate, state=state, license_type=license_type)
    # NYC parsing is still under development. We need a real, authorized plate
    # with tickets to verify the Finance fields and parking filter. Report only
    # after checking every page so a partial release cannot signal success.
    with monitor_ticket_parse("NYC") as counts:
        result = _read_tickets(identity, counts)
    if counts.unknown and not result:
        # A new label may be a parking ticket. Never establish an empty baseline
        # from ambiguous rows, but keep known parking tickets in mixed releases.
        raise ValueError("NYC returned unclassified violations without a verified parking result")
    return result


def _read_tickets(identity, counts):
    result = []
    seen = set()

    def query(**params):
        # Use the shared reader. HTTP client request logs can expose plate query strings.
        body = nyc_source.query(DATASET, **identity, **params)
        if not isinstance(body, list):
            raise ValueError("Invalid NYC response")
        return body

    def count():
        rows = query(**{"$select": "count(*) as n"})
        if len(rows) != 1 or not re.fullmatch("[0-9]+", str(rows[0]["n"])):
            raise ValueError("Invalid NYC ticket count")
        return int(rows[0]["n"])

    counts.stage = Stage.COUNT
    total = count()
    if not 0 <= total <= 10000:
        raise ValueError("Unexpected NYC history size")
    counts.returned = total
    has_violation_field = False
    for offset in range(0, total, PAGE):
        counts.stage = Stage.PAGE
        page = query(
            **{"$select": FIELDS, "$order": "summons_number", "$limit": PAGE, "$offset": offset}
        )
        if len(page) != min(PAGE, total - offset):
            raise ValueError("Incomplete NYC ticket page")
        for row in page:
            counts.stage = Stage.IDENTITY
            counts.matched = False
            number = str(row.get("summons_number", ""))
            if (
                any(row.get(k) != v for k, v in identity.items())
                or not re.fullmatch("[0-9]{10}", number)
                or number in seen
            ):
                raise ValueError("NYC ticket identity mismatch")
            counts.matched = True
            seen.add(number)
            counts.stage = Stage.ROW
            has_violation_field |= "violation" in row
            if ticket := normalize(row):
                result.append(ticket)
                counts.parsed = len(result)
            elif not is_camera((row.get("violation") or "").strip().upper()):
                counts.unknown += 1
    counts.stage = Stage.TOTALS
    if total and count() != total:
        raise ValueError("NYC release changed during lookup")
    if total and not has_violation_field:
        counts.stage = Stage.LABEL
        raise ValueError("NYC response missing violation field")
    return result
