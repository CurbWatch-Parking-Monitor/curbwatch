import gzip
import json

from django.conf import settings
from django.core.management.base import BaseCommand
from django.utils import timezone

from core.models import City
from core.providers import status_defaults
from core.providers.ticket_agencies import BALTIMORE, BALTIMORE_MONITORING, PASSPORT, TICKET_ONLY
from core.snapshots import prepare, publish


def street_geometry(code):
    with gzip.open(settings.BASE_DIR / "seeds" / f"{code}.json.gz") as source:
        return json.load(source)


class Command(BaseCommand):
    help = "Register Maryland ticket issuers and install street geometry without ticket activity."

    def handle(self, **options):
        for code, agency in PASSPORT.items():
            # Upgrade existing monitoring records in place. Never overwrite a newer city map.
            if City.objects.filter(pk=code, coverage_end__isnull=False).exists():
                continue
            data = dict(
                version=4,
                city=agency.name + ", MD",
                timeZone="America/New_York",
                weeks=0,
                categories=[],
                streets=street_geometry(code),
                coverageStart="2026-10-06",
                coverageEnd="2026-10-06",
                generatedAt="2026-10-06T00:00:00Z",
                attribution="U.S. Census Bureau · 2026 TIGER/Line streets and places",
            )
            publish(code, prepare(code, data))
            if options["verbosity"]:
                self.stdout.write(f"Installed streets for {agency.name}")
        City.objects.get_or_create(
            code=BALTIMORE,
            defaults=dict(
                **status_defaults(BALTIMORE),
                name=TICKET_ONLY[BALTIMORE] + ", MD",
                state="MD",
                timezone="America/New_York",
                weeks=0,
                generated_at=timezone.now(),
                revision="",
                snapshot=b"",
                summary=BALTIMORE_MONITORING.copy(),
            ),
        )
