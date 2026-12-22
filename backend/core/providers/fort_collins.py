"""One-time, read-only Fort Collins Parking Services searches."""

from html.parser import HTMLParser

import httpx

from .nyc_finance import valid_plate
from .syracuse_portal import PortalError

SITE = "https://fcgov.t2hosted.com"
PORTAL = SITE + "/Account/Portal"
SEARCH = "/Account/Citations/Search"
TOKEN = "__RequestVerificationToken"
NO_MATCH = (
    "The plate number you entered does not match any vehicles in the system. "
    "This could be due to an entry error (please try again.) Do not enter any spaces in the "
    "license plate number, and be sure to specify the correct STATE. You may also try searching "
    "by entering a citation number. If you received a citation recently, it is possible it has "
    "not yet been entered into the system. Please try again on the next business day."
)
# T2 assigns its own numeric IDs. Resolve them by label on every fresh form.
STATE_NAMES = {
    "AL": "ALABAMA",
    "AK": "ALASKA",
    "AZ": "ARIZONA",
    "AR": "ARKANSAS",
    "CA": "CALIFORNIA",
    "CO": "COLORADO",
    "CT": "CONNECTICUT",
    "DE": "DELAWARE",
    "DC": "DISTRICT OF COLUMBIA",
    "FL": "FLORIDA",
    "GA": "GEORGIA",
    "HI": "HAWAII",
    "ID": "IDAHO",
    "IL": "ILLINOIS",
    "IN": "INDIANA",
    "IA": "IOWA",
    "KS": "KANSAS",
    "KY": "KENTUCKY",
    "LA": "LOUISIANA",
    "ME": "MAINE",
    "MD": "MARYLAND",
    "MA": "MASSACHUSETTS",
    "MI": "MICHIGAN",
    "MN": "MINNESOTA",
    "MS": "MISSISSIPPI",
    "MO": "MISSOURI",
    "MT": "MONTANA",
    "NE": "NEBRASKA",
    "NV": "NEVADA",
    "NH": "NEW HAMPSHIRE",
    "NJ": "NEW JERSEY",
    "NM": "NEW MEXICO",
    "NY": "NEW YORK",
    "NC": "NORTH CAROLINA",
    "ND": "NORTH DAKOTA",
    "OH": "OHIO",
    "OK": "OKLAHOMA",
    "OR": "OREGON",
    "PA": "PENNSYLVANIA",
    "RI": "RHODE ISLAND",
    "SC": "SOUTH CAROLINA",
    "SD": "SOUTH DAKOTA",
    "TN": "TENNESSEE",
    "TX": "TEXAS",
    "UT": "UTAH",
    "VT": "VERMONT",
    "VA": "VIRGINIA",
    "WA": "WASHINGTON",
    "WV": "WEST VIRGINIA",
    "WI": "WISCONSIN",
    "WY": "WYOMING",
    "AS": "AMERICAN SAMOA",
    "GU": "GUAM",
    "MP": "NORTHERN MARIANA ISLANDS",
    "PR": "PUERTO RICO",
    "VI": "VIRGIN ISLANDS",
}


class SearchPage(HTMLParser):
    """Read only the public citation form and its validation summary."""

    def __init__(self, state):
        super().__init__()
        self.state = STATE_NAMES[state]
        self.forms = 0
        self.in_form = self.in_states = False
        self.option = None
        self.label = ""
        self.ids = []
        self.tokens = []
        self.plates = []
        self.citations = []
        self.alerts = 0
        self.selected = []
        self.summary = False
        self.in_error = False
        self.errors = []
        self.title = ""
        self.in_title = False
        self.conflict = False

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        classes = (a.get("class") or "").split()
        if tag == "title":
            self.in_title = True
        if "alert" in classes:
            self.alerts += 1
        if tag == "table":
            self.conflict = True
        if tag == "div" and "validation-summary-errors" in classes:
            self.summary = True
        if tag == "li" and self.summary:
            self.in_error = True
            self.errors.append("")
        if tag == "form":
            self.in_form = a.get("action") == SEARCH and (a.get("method") or "").lower() == "post"
            self.forms += self.in_form
        if not self.in_form or "disabled" in a:
            return
        name, value = a.get("name"), a.get("value") or ""
        if tag == "input":
            if name == TOKEN and a.get("type") == "hidden" and value:
                self.tokens.append(value)
            elif name == "PlateNumber":
                self.plates.append(value)
            elif name == "CitationNumber":
                self.citations.append(value)
        elif tag == "select":
            self.in_states = name == "StateId"
        elif tag == "option" and self.in_states:
            if "selected" in a:
                self.selected.append(value)
            self.option = value
            self.label = ""

    def handle_data(self, data):
        if self.in_title:
            self.title += data
        if self.option:
            self.label += data
        if self.in_error:
            self.errors[-1] += data

    def handle_endtag(self, tag):
        if tag == "title":
            self.in_title = False
        if tag == "option":
            if self.option and self.label.strip().upper() == self.state:
                self.ids.append(self.option)
            self.option = None
        if tag == "select":
            self.in_states = False
        if tag == "form":
            self.in_form = False
        if tag == "li":
            self.in_error = False
        if tag == "div":
            self.summary = False

    def valid(self):
        return (
            self.forms == len(self.tokens) == len(self.ids) == 1
            and self.ids[0].isdecimal()
            and self.citations == [""]
            and not self.conflict
        )


def _page(response, state):
    if (
        response.status_code != 200
        or response.headers.get("content-type", "").split(";")[0] != "text/html"
    ):
        raise PortalError("Fort Collins search unavailable")
    page = SearchPage(state)
    page.feed(response.text)
    page.close()
    return page


def lookup(plate, state):
    if not valid_plate(plate) or state not in STATE_NAMES:
        raise PortalError("Unsupported registration")
    try:
        # Keep the form token and cookies together for this single search.
        with httpx.Client(
            timeout=6, follow_redirects=False, headers={"User-Agent": "CurbWatch/0.1"}
        ) as client:
            form = _page(client.get(PORTAL), state)
            if (
                not form.valid()
                or form.title.strip() != "City of Fort Collins - Parking Portal"
                or form.plates != [""]
                or form.errors
                or form.alerts
            ):
                raise PortalError("Fort Collins search form unavailable")
            response = client.post(
                SITE + SEARCH,
                headers={"Referer": PORTAL},
                data={
                    TOKEN: form.tokens[0],
                    "CitationNumber": "",
                    "StateId": form.ids[0],
                    "PlateNumber": plate,
                },
            )
            result = _page(response, state)
    except (httpx.HTTPError, ValueError):
        raise PortalError("Fort Collins search unavailable") from None

    # The portal explicitly warns that recent tickets might not yet be entered.
    # Never convert this validation message or an unfamiliar page to an empty list.
    if (
        result.valid()
        and result.selected == result.ids == form.ids
        and result.plates == [plate]
        and result.alerts == 1
        and len(result.errors) == 1
        and " ".join(result.errors[0].split()) == NO_MATCH
    ):
        return "no_vehicle_match"
    return "review_required"
