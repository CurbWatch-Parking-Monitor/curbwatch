import json
from pathlib import Path

from django.core.management.base import BaseCommand, CommandError

from core.models import City
from core.snapshots import prepare, publish


class Command(BaseCommand):
    help = "Load a public aggregate in CurbWatch v1 format."

    def add_arguments(self, parser):
        parser.add_argument("code")
        parser.add_argument("path", type=Path)
        parser.add_argument("--if-empty", action="store_true")

    def handle(self, code, path, if_empty, **options):
        if if_empty and City.objects.filter(pk=code).exists():
            return
        try:
            values, blocks = prepare(code, json.loads(path.read_bytes()))
            publish(code, (values, blocks))
        except (TypeError, KeyError, ValueError, OSError) as exc:
            raise CommandError(f"Invalid snapshot: {exc}") from exc
        self.stdout.write(f"{code} {values['summary']}")
