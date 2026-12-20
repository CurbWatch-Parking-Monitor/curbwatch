"""Baltimore City Finance publishes both parking and moving violations."""

import re
from datetime import UTC, datetime
from decimal import Decimal
from zoneinfo import ZoneInfo

import httpx

from .montgomery_portal import STATES, valid_plate
from .syracuse_portal import PortalError
from .ticket_diagnostics import Stage, monitor_ticket_parse

URL = (
    "https://services1.arcgis.com/UWYHeuuJISiGmgXx/arcgis/rest/services/"
    "Finance_Parking_Fines/FeatureServer/0/query"
)
# Finance publishes both padded and unpadded violation codes. Exclude
# automated enforcement, moving violations and unknown classifications.
PARKING = {*range(1, 21), 22, 23, 25, 26, 27, 28, *range(41, 48), 50, 51, 52, 99}
CODES = frozenset(s for code in PARKING for s in (str(code), f"{code:03d}"))
FILTER = ",".join(f"'{code}'" for code in sorted(CODES))
FIELDS = "ESRI_OID,Tag,State,Citation,ViolCode,Description,Address,ViolDate,Balance,ViolFine"
PAGE_SIZE = 500


def amount(value):
    if value is None:
        return None
    if type(value) not in (int, float) or not 0 <= value <= 1000000:
        raise PortalError("Invalid Baltimore amount")
    cents = Decimal(str(value)) * 100
    if cents != int(cents):
        raise PortalError("Fractional Baltimore cents")
    return int(cents)


def issue_time(ms):
    # Finance_Parking_Fines encodes Eastern wall time as UTC milliseconds.
    # Matched against ViolDateEST in the annual layer in summer and winter.
    return datetime.fromtimestamp(ms / 1000, UTC).replace(tzinfo=ZoneInfo("America/New_York"))


def ticket(row):
    number = row.get("Citation")
    timestamp = row.get("ViolDate")
    description = row.get("Description")
    location = row.get("Address") or ""
    if (
        not isinstance(number, str)
        or not re.fullmatch(r"[A-Za-z0-9-]{1,80}", number)
        or row.get("ViolCode") not in CODES
        or type(timestamp) is not int
        or not 0 < timestamp < 4102444800000
        or not isinstance(description, str)
        or not description.strip()
        or not isinstance(location, str)
    ):
        raise PortalError("Invalid Baltimore parking ticket")
    issued = issue_time(timestamp)
    balance = amount(row.get("Balance"))
    return dict(
        ticket_number=number,
        issued_on=issued.date().isoformat(),
        issued_at=issued.isoformat(),
        description=description.strip(),
        location_name=location.strip(),
        balance_cents=balance,
        fine_cents=amount(row.get("ViolFine")),
        status="Balance due" if balance else "Zero balance" if balance == 0 else "Unknown",
    )


def query(client, where, **options):
    # Keep registration details out of request URLs.
    try:
        result = (
            client.post(URL, data=dict(f="json", where=where, returnGeometry="false", **options))
            .raise_for_status()
            .json()
        )
    except (httpx.HTTPError, ValueError):
        raise PortalError("Baltimore Finance unavailable") from None
    if not isinstance(result, dict) or "error" in result:
        raise PortalError("Invalid Baltimore Finance response")
    return result


def check(plate, state):
    if not valid_plate(plate) or state not in STATES:
        raise PortalError("Invalid Baltimore registration")
    where = (
        f"State='{state}' AND Tag='{plate}' AND (isDeleted=0 OR isDeleted IS NULL) "
        f"AND ViolCode IN ({FILTER})"
    )
    with httpx.Client(timeout=30, follow_redirects=False) as client:
        total = query(client, where, returnCountOnly="true").get("count")
        with monitor_ticket_parse("BALTIMORE") as counts:
            counts.stage = Stage.COUNT
            if type(total) is not int or total < 0 or total > 50000:
                raise PortalError("Invalid Baltimore result count")
            counts.returned = total
            result = {}
            last_oid = -1
            while len(result) < total:
                counts.stage = Stage.PAGE
                page = query(
                    client,
                    where,
                    outFields=FIELDS,
                    orderByFields="ESRI_OID ASC",
                    resultOffset=len(result),
                    resultRecordCount=PAGE_SIZE,
                )
                records = page.get("features")
                if not isinstance(records, list) or not 0 < len(records) <= min(
                    PAGE_SIZE, total - len(result)
                ):
                    raise PortalError("Incomplete Baltimore ticket page")
                for record in records:
                    row = record.get("attributes") if isinstance(record, dict) else None
                    counts.stage = Stage.IDENTITY
                    if not isinstance(row, dict) or (row.get("Tag"), row.get("State")) != (
                        plate,
                        state,
                    ):
                        counts.matched = False
                        raise PortalError("Baltimore registration mismatch")
                    counts.matched = True
                    counts.stage = Stage.ROW
                    item = ticket(row)
                    oid = row.get("ESRI_OID")
                    number = item["ticket_number"]
                    if type(oid) is not int or oid <= last_oid or number in result:
                        raise PortalError("Duplicate or reordered Baltimore ticket")
                    last_oid = oid
                    result[number] = item
                    counts.parsed = len(result)
                counts.stage = Stage.TOTALS
                if page.get("exceededTransferLimit", False) is not (len(result) < total):
                    raise PortalError("Baltimore page disagrees with total")
            return list(result.values())
