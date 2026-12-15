"""DC's read-only plate lookup. Never submit the result page's payment form."""

import re
from datetime import datetime
from decimal import Decimal
from html.parser import HTMLParser

import httpx

from .capsolver import solve_image
from .syracuse_portal import PortalError
from .ticket_diagnostics import Stage, monitor_ticket_parse

BASE = "https://prodpci.etimspayments.com"
INPUT = "/pbw/include/dc_parking/input.jsp?ticketType=P"
SUBMIT = "/pbw/inputAction.doh"
CAPTCHA = "/pbw/CaptchaServlet.doh"
CAPTCHA_ERROR = "Please enter the characters as shown in the box below to move to the next page."
HEADERS = ["Ticket Number", "Issue Date", "Violation", "Location", "Amount"]


def clean(value):
    return " ".join(value.split())


class Page(HTMLParser):
    """Read only form fields, explicit errors and table cells, including nested tables."""

    def __init__(self, text):
        super().__init__(convert_charrefs=True)
        self.form = None
        self.closed = set()
        self.fields = {}
        self.captcha = None
        self.errors = []
        self.error = None
        self.select = None
        self.states = set()
        self.rows = []
        self.stack = []
        self.text = []
        self.feed(text)
        self.close()

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "form":
            self.form = attrs.get("name")
        if self.form not in {"inputForm", "selectForm"}:
            return
        if tag == "input":
            self.fields.setdefault(attrs.get("name"), []).append(attrs.get("value", ""))
        if tag == "select":
            self.select = attrs.get("name")
        if tag == "option" and self.select == "statePlate" and attrs.get("value"):
            self.states.add(attrs["value"])
        if tag == "option" and self.select and "selected" in attrs:
            self.fields.setdefault(self.select, []).append(attrs.get("value", ""))
        if tag == "img" and attrs.get("id") == "captcha":
            self.captcha = attrs.get("src")
        if tag == "li" and "error" in attrs.get("class", "").split():
            self.error = []
        if self.form == "selectForm":
            if tag == "tr":
                self.stack.append({"cells": [], "cell": None})
            if tag in {"td", "th"} and self.stack:
                cell = {"text": [], "class": attrs.get("class", "")}
                self.stack[-1]["cells"].append(cell)
                self.stack[-1]["cell"] = cell

    def handle_endtag(self, tag):
        if tag == "select":
            self.select = None
        if tag == "li" and self.error is not None:
            self.errors.append(clean("".join(self.error)))
            self.error = None
        if tag == "form":
            self.closed.add(self.form)
            self.form = None
        if self.form == "selectForm" and self.stack:
            if tag in {"td", "th"}:
                self.stack[-1]["cell"] = None
            if tag == "tr":
                self.rows.append(self.stack.pop()["cells"])

    def handle_data(self, data):
        if self.form in {"inputForm", "selectForm"}:
            self.text.append(data)
        if self.error is not None:
            self.error.append(data)
        if self.form == "selectForm" and self.stack and self.stack[-1]["cell"] is not None:
            self.stack[-1]["cell"]["text"].append(data)


def money(value):
    value = value.removeprefix("$").replace(",", "").strip()
    if not re.fullmatch(r"\d+\.\d{2}", value):
        raise PortalError("DC returned an invalid balance")
    return int(Decimal(value) * 100)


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
    counts.stage = Stage.IDENTITY
    identity = re.search(
        r"Inquiring Document: Plate\s+([A-Z]{2})([A-Z0-9]+)\b", clean("".join(page.text))
    )
    if (
        "selectForm" not in page.closed
        or page.stack
        or not identity
        or identity.groups() != (state, plate)
    ):
        raise PortalError("DC returned an unrecognized plate response")
    counts.matched = True
    result = []
    counts.stage = Stage.LAYOUT
    header_found = False
    for cells in page.rows:
        values = [clean("".join(cell["text"])) for cell in cells]
        if values == HEADERS:
            header_found = True
            continue
        if not header_found or len(cells) != len(HEADERS):
            continue
        counts.stage = Stage.ROW
        number, issued, description, location, amount = values
        number = number.lstrip("*")
        if not re.fullmatch(r"\d+", number):
            raise PortalError("DC returned an invalid ticket number")
        try:
            issued_on = datetime.strptime(issued, "%m/%d/%Y").date().isoformat()
        except ValueError:
            raise PortalError("DC returned an invalid issue date") from None
        style = cells[0]["class"].split()
        status = next(
            (
                label
                for color, label in (
                    ("tick-red", "Adjudication requested"),
                    ("tick-green", "Eligible for adjudication"),
                    ("tick-black", "Paid or ineligible for adjudication"),
                )
                if color in style
            ),
            "Unknown",
        )
        result.append(
            {
                "ticket_number": number,
                "issued_on": issued_on,
                "issued_at": None,
                "time_source": "date_only",
                "description": description,
                "location_name": location,
                "balance_cents": money(amount),
                "status": status,
            }
        )
        counts.parsed = len(result)
    if not result:
        raise PortalError("DC returned no recognizable ticket rows")
    counts.stage = Stage.TOTALS
    balances = [money(value) for value in page.fields.get("ticketTotalPayment", [])]
    total = page.fields.get("allTotalPayment", [])
    if (
        len({row["ticket_number"] for row in result}) != len(result)
        or balances != [row["balance_cents"] for row in result]
        or len(total) != 1
        or money(total[0]) != sum(balances)
    ):
        raise PortalError("DC returned incomplete or inconsistent ticket results")
    return result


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
