"""Read-only eTIMS response parser shared by DC and Montgomery County."""

import re
from datetime import datetime
from decimal import Decimal
from html.parser import HTMLParser

from .syracuse_portal import PortalError
from .ticket_diagnostics import Stage

SUBMIT = "/pbw/inputAction.doh"
ZERO_BALANCE = "The Plate entered has a balance of $0.00."
PLATE_NOT_FOUND = "Plate is not found"
HEADERS = ["Ticket Number", "Issue Date", "Violation", "Location", "Amount"]


def clean(value):
    return " ".join(value.split())


class Page(HTMLParser):
    """Read only form fields, explicit errors and table cells, including nested tables."""

    def __init__(self, text):
        super().__init__(convert_charrefs=True)
        self.form = None
        self.forms = []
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
        self.outside_form = []
        self.has_next = False
        self.feed(text)
        self.close()

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag in {"a", "link"} and "next" in (attrs.get("rel") or "").lower().split():
            self.has_next = True
        if tag == "form":
            self.form = attrs.get("name")
            self.forms.append((self.form, attrs.get("action")))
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
        else:
            # Some sites put the result count and navigation below the form.
            # Never use that text to establish the registration's identity.
            self.outside_form.append(data)
        if self.error is not None:
            self.error.append(data)
        if self.form == "selectForm" and self.stack and self.stack[-1]["cell"] is not None:
            self.stack[-1]["cell"]["text"].append(data)


def search_form(page, client_code):
    return (
        page.forms == [("inputForm", SUBMIT)]
        and page.closed == {"inputForm"}
        and page.fields.get("clientcode") == [client_code]
        and page.fields.get("clientAccount") == ["7"]
        and page.fields.get("requestType") == ["submit"]
        and not page.rows
        and not page.stack
        and not ({"allTotalPayment", "ticketTotalPayment"} & page.fields.keys())
    )


def empty_result(page, plate, state, *, default_state):
    # eTIMS can redisplay the agency's default state on an empty search.
    # Only allow that reset for an explicit no-match or zero-balance response
    # on the original search form. Positive results still require both IDs.
    return (
        page.errors in ([PLATE_NOT_FOUND], [ZERO_BALANCE])
        and page.fields.get("plateNumber") == [plate]
        and state in page.states
        and page.fields.get("statePlate") in ([state], [default_state])
        and not page.has_next
    )


def money(value):
    value = value.removeprefix("$").replace(",", "").strip()
    if not re.fullmatch(r"\d+\.\d{2}", value):
        raise PortalError("Ticket portal returned an invalid balance")
    return int(Decimal(value) * 100)


def read_result(page, plate, state, counts, *, dc_status=False):
    """Accept only a matching, complete ticket table with reconciled payment totals."""
    counts.stage = Stage.IDENTITY
    identities = re.findall(
        r"Inquiring Document: Plate\s+([A-Z]{2})([A-Z0-9]+)\b", clean("".join(page.text))
    )
    if "selectForm" not in page.closed or page.stack or identities != [(state, plate)]:
        raise PortalError("Ticket portal returned an unrecognized plate response")
    counts.matched = True
    result = []
    counts.stage = Stage.LAYOUT
    header_found = False
    for cells in page.rows:
        values = [clean("".join(cell["text"])) for cell in cells]
        # Visible ticket-shaped rows still warrant local review if the
        # provider renamed both its table headings and its payment fields.
        if (
            len(values) >= 2
            and re.fullmatch(r"\**\d+", values[0])
            and re.fullmatch(r"\d{1,2}/\d{1,2}/\d{4}", values[1])
        ):
            counts.visible_rows = True
        if values == HEADERS:
            header_found = True
            continue
        if not header_found or len(cells) != len(HEADERS):
            continue
        counts.stage = Stage.ROW
        number, issued, description, location, amount = values
        number = number.lstrip("*")
        if not re.fullmatch(r"\d+", number):
            raise PortalError("Ticket portal returned an invalid ticket number")
        try:
            issued_on = datetime.strptime(issued, "%m/%d/%Y").date().isoformat()
        except ValueError:
            raise PortalError("Ticket portal returned an invalid issue date") from None
        style = cells[0]["class"].split()
        status = next(
            (
                label
                for color, label in (
                    ("tick-red", "Adjudication requested"),
                    ("tick-green", "Eligible for adjudication"),
                    ("tick-black", "Paid or ineligible for adjudication"),
                )
                if dc_status and color in style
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
        raise PortalError("Ticket portal returned no recognizable ticket rows")
    counts.stage = Stage.TOTALS
    balances = [money(value) for value in page.fields.get("ticketTotalPayment", [])]
    total = page.fields.get("allTotalPayment", [])
    if (
        len({row["ticket_number"] for row in result}) != len(result)
        or balances != [row["balance_cents"] for row in result]
        or len(total) != 1
        or money(total[0]) != sum(balances)
    ):
        raise PortalError("Ticket portal returned incomplete or inconsistent ticket results")
    return result
