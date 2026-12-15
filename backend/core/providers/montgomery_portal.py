"""Read-only Montgomery County parking balance lookup for an enrolled vehicle."""

import re

import httpx

from .etims import SUBMIT, Page, clean, read_result
from .nyc_finance import STATES as REGISTRATIONS
from .nyc_finance import valid_plate
from .syracuse_portal import PortalError
from .ticket_diagnostics import Stage, monitor_ticket_parse

BASE = "https://wmq.etimspayments.com"
INPUT = "/pbw/include/montgomery/input.jsp"
ZERO = "The Plate entered has a balance of $0.00."
STATES = REGISTRATIONS - {"AS", "GU", "MP", "PR", "VI"}


def input_form(page):
    return (
        page.forms == [("inputForm", SUBMIT)]
        and page.closed == {"inputForm"}
        and page.fields.get("clientcode") == ["73"]
        and page.fields.get("clientAccount") == ["7"]
        and page.fields.get("requestType") == ["submit"]
        and not page.captcha
        and not page.rows
        and not page.stack
        and not ({"allTotalPayment", "ticketTotalPayment"} & page.fields.keys())
    )


def tickets(page, plate, state):
    with monitor_ticket_parse("MONTGOMERY") as counts:
        counts.returned = len(page.fields.get("ticketTotalPayment", [])) or None
        if page.errors:
            # On the county's explicit zero-balance page the state picker
            # resets to Maryland even after a Virginia POST. Never accept that
            # default as evidence of identity for a positive result.
            if (
                page.errors == [ZERO]
                and input_form(page)
                and page.fields.get("plateNumber") == [plate]
                and state in page.states
                and page.fields.get("statePlate") in ([state], ["MD"])
            ):
                return []
            raise PortalError("Unverified Montgomery County lookup")
        # The live positive layout still needs verification. Reuse the eTIMS
        # identity, row and amount checks, reporting only counts to Sentry.
        if [name for name, _ in page.forms] != ["selectForm"] or page.captcha:
            raise PortalError("Unexpected Montgomery County result form")
        rows = read_result(page, plate, state, counts)
        # A page subtotal can reconcile even when more tickets exist. Do not
        # submit a payment form to discover how an unseen pager works.
        counts.stage = Stage.PAGE
        text = clean(" ".join(page.text + page.outside_form))
        pages = re.findall(r"\bpage\s+(\d+)\s*(?:of|/)\s*(\d+)", text, re.I)
        ranges = re.findall(
            r"\b(\d[\d,]*)\s*(?:[-–]|to)\s*(\d[\d,]*)\s+of\s+(\d[\d,]*)\b", text, re.I
        )
        if (
            page.has_next
            or any((int(n), int(total)) != (1, 1) for n, total in pages)
            or any(
                tuple(int(v.replace(",", "")) for v in span) != (1, len(rows), len(rows))
                for span in ranges
            )
        ):
            raise PortalError("Incomplete Montgomery County ticket list")
        return rows


def check(plate, state):
    if not valid_plate(plate) or state not in STATES:
        raise PortalError("Invalid Montgomery County registration")
    try:
        with httpx.Client(
            base_url=BASE,
            timeout=30,
            follow_redirects=False,
            headers={"User-Agent": "CurbWatch/0.1 (self-hosted ticket monitor)"},
        ) as client:
            page = Page(client.get(INPUT).raise_for_status().text)
            if (
                not input_form(page)
                or page.errors
                or state not in page.states
                or page.fields.get("requestCount") != ["1"]
                or page.fields.get("plateNumber") != [""]
                or page.fields.get("ticketNumber") != [""]
            ):
                raise PortalError("Missing Montgomery County search form")
            data = {
                k: page.fields[k][0]
                for k in ("clientcode", "clientAccount", "requestType", "requestCount")
            }
            response = client.post(
                SUBMIT,
                data=data
                | dict(ticketNumber="", statePlate=state, plateNumber=plate, submit="Submit"),
                headers={"Origin": BASE, "Referer": BASE + INPUT},
            )
            response.raise_for_status()
            return tickets(Page(response.text), plate, state)
    except httpx.HTTPError:
        raise PortalError("Montgomery County ticket portal unavailable") from None
