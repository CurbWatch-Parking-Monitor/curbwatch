"""Trusted connectors are optional. Any city can import a local v1 snapshot."""

from django.conf import settings

from . import (
    buffalo,
    buffalo_portal,
    dc_portal,
    new_york_city,
    nyc_finance,
    syracuse,
    syracuse_portal,
    washington_dc,
)

IMPORTERS = {
    buffalo.CODE: buffalo,
    "us-ny-syracuse": syracuse,
    washington_dc.CODE: washington_dc,
    new_york_city.CODE: new_york_city,
}
CHECKERS = {
    buffalo.CODE: buffalo_portal.check,
    "us-ny-syracuse": syracuse_portal.check,
    washington_dc.CODE: dc_portal.check,
    new_york_city.CODE: nyc_finance.check,
}


def enabled_checkers():
    return {
        code: checker
        for code, checker in CHECKERS.items()
        if (code != washington_dc.CODE or settings.ENABLE_DC_CHECKS)
        and (code != new_york_city.CODE or settings.ENABLE_NYC_CHECKS)
    }
