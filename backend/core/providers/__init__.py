"""Trusted connectors are optional. Any city can import a local snapshot."""

from django.conf import settings

from . import (
    buffalo,
    buffalo_portal,
    dc_portal,
    montgomery,
    montgomery_portal,
    new_york_city,
    nyc_finance,
    syracuse,
    syracuse_portal,
    washington_dc,
)

IMPORTERS = {
    montgomery.CODE: montgomery,
    buffalo.CODE: buffalo,
    "us-ny-syracuse": syracuse,
    washington_dc.CODE: washington_dc,
    new_york_city.CODE: new_york_city,
}
CHECKERS = {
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
        if (code != montgomery.CODE or settings.ENABLE_MONTGOMERY_CHECKS)
        and (code != washington_dc.CODE or settings.ENABLE_DC_CHECKS)
        and (code != new_york_city.CODE or settings.ENABLE_NYC_CHECKS)
    }
