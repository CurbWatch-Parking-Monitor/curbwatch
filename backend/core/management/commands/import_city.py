import gzip
import json
import zlib
from pathlib import Path

from django.core.management.base import BaseCommand, CommandError

from core.models import City
from core.snapshots import prepare, publish


class Command(BaseCommand):
    help = "Load an hourly (v1), weekday (v2), citywide (v3) or streets-only (v4) public map."

    def add_arguments(self, parser):
        parser.add_argument("code")
        parser.add_argument("path", type=Path)
        parser.add_argument("--if-empty", action="store_true")

    def handle(self, code, path, if_empty, **options):
        if if_empty and City.objects.filter(pk=code, coverage_end__isnull=False).exists():
            return
        try:
            with gzip.open(path, "rb") if path.suffix == ".gz" else path.open("rb") as source:
                values, blocks = prepare(code, json.load(source))
            publish(code, (values, blocks))
        except (TypeError, KeyError, ValueError, OSError, EOFError, zlib.error) as exc:
            raise CommandError(f"Invalid snapshot: {exc}") from exc
        self.stdout.write(f"{code} {values['summary']}")
