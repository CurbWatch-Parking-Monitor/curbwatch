"""DC's read-only plate lookup. Never submit the result page's payment form."""

import re

import httpx

from .capsolver import solve_image
from .etims import SUBMIT, Page, read_result
from .syracuse_portal import PortalError
from .ticket_diagnostics import monitor_ticket_parse

BASE = "https://prodpci.etimspayments.com"
INPUT = "/pbw/include/dc_parking/input.jsp?ticketType=P"
CAPTCHA = "/pbw/CaptchaServlet.doh"
CAPTCHA_ERROR = "Please enter the characters as shown in the box below to move to the next page."


def tickets(page, plate, state):
    if page.errors == [CAPTCHA_ERROR]:
        raise PortalError("DC rejected the ticket lookup")
    # DC parsing is still under development. We need a positive result from an
    # authorized real plate to verify the table layout. An error means the
    # response could not be verified, never that the driver has no tickets.
    with monitor_ticket_parse("DC") as counts:
        counts.returned = len(page.fields.get("ticketTotalPayment", [])) or None
        return _read_tickets(page, plate, state, counts)


def _read_tickets(page, plate, state, counts):
    if page.errors:
        # Only this exact, explicit response establishes an empty lookup.
        if (
            page.errors == ["Plate is not found"]
            and "inputForm" in page.closed
            and "selectForm" not in page.closed
            and not page.rows
            and not counts.returned
            and page.fields.get("plateNumber") == [plate]
            and page.fields.get("statePlate") == [state]
        ):
            return []
        raise PortalError("DC rejected the ticket lookup")
    return read_result(page, plate, state, counts, dc_status=True)


def check(plate, state):
    if not re.fullmatch(r"[A-Z0-9]{1,10}", plate) or not re.fullmatch(r"[A-Z]{2}", state):
        raise PortalError("DC requires a plate and registration state")
    try:
        with httpx.Client(
            base_url=BASE,
            timeout=30,
            follow_redirects=False,
            headers={"User-Agent": "CurbWatch/0.1 (self-hosted ticket monitor)"},
        ) as client:
            # At most two paid solves. Only an explicit CAPTCHA rejection is retried.
            for attempt in range(2):
                response = client.get(INPUT)
                response.raise_for_status()
                page = Page(response.text)
                required = {"clientcode", "requestType", "requestCount", "clientAccount"}
                if (
                    "inputForm" not in page.closed
                    or page.captcha != CAPTCHA
                    or not required <= page.fields.keys()
                ):
                    raise PortalError("DC did not provide its ticket search form")
                if state not in page.states:
                    raise PortalError("DC does not support this registration state")
                image = client.get(CAPTCHA)
                image.raise_for_status()
                if not image.headers.get("content-type", "").startswith("image/"):
                    raise PortalError("DC did not provide a CAPTCHA image")
                answer = solve_image(image.content)
                fields = {key: page.fields[key][0] for key in required}
                response = client.post(
                    SUBMIT,
                    data=fields
                    | {
                        "requestType": "submit",
                        "ticketNumber": "",
                        "statePlate": state,
                        "plateNumber": plate,
                        "captchaSText": answer,
                        "submit": "Submit",
                    },
                    headers={"Origin": BASE, "Referer": BASE + INPUT},
                )
                response.raise_for_status()
                page = Page(response.text)
                if page.errors == [CAPTCHA_ERROR] and attempt == 0:
                    continue
                return tickets(page, plate, state)
    except httpx.HTTPError:
        raise PortalError("DC ticket portal unavailable") from None
