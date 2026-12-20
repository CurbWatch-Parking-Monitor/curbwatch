from django.core.management.base import BaseCommand
from django.utils import timezone

from core.models import City
from core.providers.ticket_agencies import BALTIMORE_MONITORING, PASSPORT, TICKET_ONLY


class Command(BaseCommand):
    help = "Register all supported ticket issuers without publishing empty street maps."

    def handle(self, **options):
        for code in sorted(TICKET_ONLY):
            agency = PASSPORT.get(code)
            _, created = City.objects.get_or_create(
                code=code,
                defaults=dict(
                    name=TICKET_ONLY[code] + ", MD",
                    state="MD",
                    timezone="America/New_York",
                    weeks=0,
                    generated_at=timezone.now(),
                    revision="",
                    snapshot=b"",
                    summary=(
                        {"ticket_only": True, "provider": "Passport", "portal": agency.origin + "/"}
                        if agency
                        else BALTIMORE_MONITORING.copy()
                    ),
                ),
            )
            if created and options["verbosity"]:
                self.stdout.write(f"Registered ticket monitoring for {TICKET_ONLY[code]}")
