import gzip
import json
from pathlib import Path
from time import monotonic

from django.core.management.base import BaseCommand

from core.providers import new_york_city
from core.snapshots import prepare


class Command(BaseCommand):
    help = "Check NYC map placement by borough without publishing or looking up vehicles."

    def add_arguments(self, parser):
        parser.add_argument("--write-seed", type=Path, metavar="FILE.json.gz")

    def handle(self, write_seed, **options):
        start = monotonic()
        snapshot, report = new_york_city.stage()
        values, _ = prepare(new_york_city.CODE, snapshot)
        if write_seed:
            write_seed.write_bytes(gzip.compress(values["snapshot"], compresslevel=5, mtime=0))
        report["elapsed_seconds"] = round(monotonic() - start, 1)
        self.stdout.write(json.dumps(report, indent=2))
