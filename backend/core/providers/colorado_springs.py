"""One driver-requested Colorado Springs Municipal Court plate search.

nCourt doesn't take a state. Never assign a case or a balance to a registration.
Only the court's explicit empty response has a machine-verifiable meaning.
"""

from html.parser import HTMLParser

import httpx

from .nyc_finance import valid_plate
from .syracuse_portal import PortalError

ACTION = "./x-onlinepayments.aspx?juris=936BE52E-C56E-460D-A461-3AF6C25A19FD"
URL = "https://www.ncourt.com/x-press/" + ACTION[2:]
PREFIX = "ctl00$ctnBody$JurisCOCOColoradoSpringsMunicipalCourtUserControlsRecordSearch$"
TYPE = PREFIX + "ddRecordType"
FIELD = PREFIX + "txtSearchFieldMulti1"
SEARCH = PREFIX + "cmdSearch"
MESSAGE = PREFIX.removeprefix("ctl00$").replace("$", "_") + "lblMessage"
EMPTY = "No payable records match your search criteria"


class SearchForm(HTMLParser):
    def __init__(self, response):
        super().__init__()
        if response.status_code != 200 or not response.headers.get("content-type", "").startswith(
            "text/html"
        ):
            raise PortalError("Court search unavailable")
        self.hidden = {}
        self.forms = []
        self.complete = False
        self.in_types = self.in_plate = self.in_message = False
        self.plate_label = ""
        self.plate_selected = False
        self.values = []
        self.search = False
        self.messages = []
        self.feed(response.text)
        self.close()
        if self.forms != [ACTION] or not self.complete:
            raise PortalError("Unexpected court form")

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        name = a.get("name")
        if tag == "form":
            self.forms.append(a.get("action"))
        elif tag == "select":
            self.in_types = name == TYPE
        elif tag == "option" and self.in_types:
            self.in_plate = a.get("value") == "3"
            if self.in_plate:
                self.plate_selected = "selected" in a
        elif tag == "span" and a.get("id") == MESSAGE:
            self.in_message = True
        elif tag == "input":
            if a.get("type") == "hidden" and name:
                self.hidden[name] = a.get("value", "")
            elif name == FIELD:
                self.values.append(a.get("value", ""))
            elif name == SEARCH and a.get("value") == "Search":
                self.search = True

    def handle_endtag(self, tag):
        if tag == "form":
            self.complete = True
        elif tag == "select":
            self.in_types = self.in_plate = False
        elif tag == "option":
            self.in_plate = False
        elif tag == "span":
            self.in_message = False

    def handle_data(self, data):
        if self.in_plate:
            self.plate_label += data.strip()
        if self.in_message and data.strip():
            self.messages.append(data.strip())

    def ready(self, selected, plate=""):
        return (
            self.plate_label == "License Plate"
            and self.plate_selected == selected
            and self.values == [plate]
            and self.search
            and bool(self.hidden.get("__VIEWSTATE"))
            and bool(self.hidden.get("__EVENTVALIDATION"))
        )

    def submit(self, client, plate=""):
        if not self.ready(bool(plate)) or self.messages:
            raise PortalError("Unexpected court search fields")
        fields = {**self.hidden, TYPE: "3", FIELD: plate}
        if plate:
            fields[SEARCH] = "Search"
        else:
            fields.update(__EVENTTARGET=TYPE, __EVENTARGUMENT="")
        return SearchForm(client.post(URL, data=fields))


def lookup(plate):
    if not valid_plate(plate):
        raise PortalError("Invalid plate")
    try:
        with httpx.Client(
            timeout=4,
            follow_redirects=False,
            headers={"User-Agent": "CurbWatch/0.1 (driver-requested court lookup)"},
        ) as client:
            form = SearchForm(client.get(URL))
            selected = form.submit(client)
            result = selected.submit(client, plate)
    except httpx.HTTPError:
        raise PortalError("Court search unavailable") from None
    if result.ready(True, plate) and result.messages == [EMPTY]:
        return "no_payable_records"
    # Never infer a positive match from an unfamiliar result or a form error.
    return "review_required"
