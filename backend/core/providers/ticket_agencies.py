"""Issuers requiring separate consent for each registration, independent of map coverage."""

from dataclasses import dataclass


@dataclass(frozen=True)
class PassportAgency:
    name: str
    tenant: str
    signal: str
    operator: str | None = None

    @property
    def origin(self):
        return f"https://{self.tenant}.rmcpay.com"


# Only two public captures pin an operator. Other tenants must identify
# themselves through their own settings before receiving a registration.
PASSPORT = {
    "us-md-prince-georges-county": PassportAgency(
        "Prince George’s County", "princegeorgescountymd", "PGCOUNTY", "1420"
    ),
    "us-md-frederick": PassportAgency("Frederick", "frederickmd", "FREDERICK", "1363"),
    "us-md-annapolis": PassportAgency("Annapolis", "annapolisparking", "ANNAPOLIS"),
    "us-md-howard-county": PassportAgency("Howard County", "howardcountymd", "HOWARD"),
    "us-md-greenbelt": PassportAgency("Greenbelt", "greenbeltmd", "GREENBELT"),
    "us-md-hyattsville": PassportAgency("Hyattsville", "hyattsville", "HYATTSVILLE"),
    "us-md-laurel": PassportAgency("Laurel", "laurelmd", "LAUREL"),
}
BALTIMORE = "us-md-baltimore-city"
# The legacy ticket_only field selects the opt-in monitoring flow on web and iOS.
# Keep it independent of map coverage when Baltimore publishes its first map.
BALTIMORE_MONITORING = {
    "ticket_only": True,
    "provider": "Baltimore City Open Data",
    "portal": "https://pay.baltimorecity.gov/parkingfines/",
}
TICKET_ONLY = {code: agency.name for code, agency in PASSPORT.items()} | {
    BALTIMORE: "Baltimore City"
}
