import json

from django.core.management.base import BaseCommand, CommandError

from core.archive import synchronize
from core.models import City
from core.providers import IMPORTERS, washington_dc


class Command(BaseCommand):
    help = "Refresh the municipal data and publish the activity map."

    def add_arguments(self, parser):
        parser.add_argument("code", choices=sorted(IMPORTERS))

    def handle(self, code, **options):
        if code != washington_dc.CODE and not City.objects.filter(pk=code).exists():
            raise CommandError("Initialize the city with import_city first.")
        self.stdout.write(json.dumps(synchronize(code), indent=2))
