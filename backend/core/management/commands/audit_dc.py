import gzip
import json
from pathlib import Path
from time import monotonic

from django.core.management.base import BaseCommand

from core.providers import washington_dc
from core.snapshots import prepare


class Command(BaseCommand):
    help = "Validate Washington, DC coverage and print aggregate diagnostics without publishing."

    def add_arguments(self, parser):
        parser.add_argument(
            "--write-seed",
            type=Path,
            metavar="FILE.json.gz",
            help="Write the validated aggregate only, compressed for backend startup.",
        )

    def handle(self, write_seed, **options):
        start = monotonic()
        snapshot, report = washington_dc.stage()
        values, _ = prepare(washington_dc.CODE, snapshot)
        if write_seed:
            write_seed.write_bytes(gzip.compress(values["snapshot"], mtime=0))
        report["elapsed_seconds"] = round(monotonic() - start, 1)
        self.stdout.write(json.dumps(report, indent=2))
