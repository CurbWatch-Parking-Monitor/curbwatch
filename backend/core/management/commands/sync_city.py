import json
from datetime import date

from django.core.management.base import BaseCommand, CommandError

from core.archive import synchronize
from core.models import City
from core.providers import IMPORTERS, montgomery, new_york_city, washington_dc


class Command(BaseCommand):
    help = "Backfill all public parking history on first sync, then import changed ranges."

    def add_arguments(self, parser):
        parser.add_argument("code", choices=sorted(IMPORTERS))
        parser.add_argument(
            "--full",
            action="store_true",
            help="Reconcile all covered dates, including corrections that did not change counts.",
        )
        parser.add_argument(
            "--since",
            type=date.fromisoformat,
            metavar="YYYY-MM-01",
            help=(
                "Recheck DC counts back to this month or refresh the NYC inventory. "
                "First sync always loads all history."
            ),
        )

    def handle(self, code, full, since, **options):
        if (
            code not in (washington_dc.CODE, montgomery.CODE)
            and not City.objects.filter(pk=code).exists()
        ):
            raise CommandError("Initialize the city with import_city first.")
        if since and (
            IMPORTERS[code] not in (new_york_city, washington_dc)
            or since.day != 1
            or since > date.today()
        ):
            raise CommandError("--since requires a past or current month start for DC or NYC.")
        self.stdout.write(json.dumps(synchronize(code, full=full, since=since), indent=2))
