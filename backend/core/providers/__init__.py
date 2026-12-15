"""Trusted connectors are optional. Any city can import a local snapshot."""

from functools import partial

from django.conf import settings

from . import (
    baltimore,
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

IMPORTERS = {
    denver.CODE: denver,
    montgomery.CODE: montgomery,
    buffalo.CODE: buffalo,
    "us-ny-syracuse": syracuse,
    washington_dc.CODE: washington_dc,
    new_york_city.CODE: new_york_city,
}
CHECKERS = {
    BALTIMORE: baltimore.check,
    **{code: partial(passport.check, city=code) for code in PASSPORT},
    montgomery.CODE: montgomery_portal.check,
    buffalo.CODE: buffalo_portal.check,
    "us-ny-syracuse": syracuse_portal.check,
    washington_dc.CODE: dc_portal.check,
    new_york_city.CODE: nyc_finance.check,
}


def enabled_checkers():
    return {
        code: checker
        for code, checker in CHECKERS.items()
        if (code not in PASSPORT or code in settings.PASSPORT_ENABLED_CITIES)
        and (code != BALTIMORE or settings.ENABLE_BALTIMORE_CHECKS)
        and (code != montgomery.CODE or settings.ENABLE_MONTGOMERY_CHECKS)
        and (code != washington_dc.CODE or settings.ENABLE_DC_CHECKS)
        and (code != new_york_city.CODE or settings.ENABLE_NYC_CHECKS)
    }
