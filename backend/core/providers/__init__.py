"""Trusted connectors are optional. Any city can import a local v1 snapshot."""

from . import syracuse, syracuse_portal

IMPORTERS = {"us-ny-syracuse": syracuse.build}
CHECKERS = {"us-ny-syracuse": syracuse_portal.check}
