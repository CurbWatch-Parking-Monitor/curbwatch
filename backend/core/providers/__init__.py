"""Public imports and supported vehicle providers."""

from functools import partial

from . import (
    baltimore,
    baltimore_archive,
    buffalo,
    buffalo_portal,
    dc_portal,
    denver,
    montgomery,
    montgomery_portal,
    new_york_city,
    nyc_finance,
    passport,
    syracuse,
    syracuse_portal,
    washington_dc,
)
from .ticket_agencies import BALTIMORE, PASSPORT

# These bundled snapshots can be reimported on request. They have no nightly feed.
STREET_MAPS = {
    "us-co-boulder": "boulder.json.gz",
    "us-co-colorado-springs": "colorado-springs.json.gz",
}
IMPORTERS = {
    BALTIMORE: baltimore_archive,
    denver.CODE: denver,
    montgomery.CODE: montgomery,
    buffalo.CODE: buffalo,
    "us-ny-syracuse": syracuse,
    washington_dc.CODE: washington_dc,
    new_york_city.CODE: new_york_city,
}
# Only municipal archives that publish a ticket outcome. Private checkers
# and aggregate-only maps do not establish this capability.
STATUS_FIELDS = {
    "us-ny-syracuse": "status",
    washington_dc.CODE: "DISPOSITION_DESC",
    BALTIMORE: "GeneralStatus",
}


def status_defaults(code):
    return {"ticket_status_lookback_days": 120} if code in STATUS_FIELDS else {}


CHECKERS = {
    BALTIMORE: baltimore.check,
    **{code: partial(passport.check, city=code) for code in PASSPORT},
    montgomery.CODE: montgomery_portal.check,
    buffalo.CODE: buffalo_portal.check,
    "us-ny-syracuse": syracuse_portal.check,
    washington_dc.CODE: dc_portal.check,
    new_york_city.CODE: nyc_finance.check,
}
