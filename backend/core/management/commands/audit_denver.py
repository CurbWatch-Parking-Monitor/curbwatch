import gzip
import json
from pathlib import Path

from django.core.management.base import BaseCommand

from core.providers import denver
from core.snapshots import prepare


class Command(BaseCommand):
    help = "Validate Denver's public map and citywide totals without publishing."

    def add_arguments(self, parser):
        parser.add_argument("--write-seed", type=Path, metavar="FILE.json.gz")

    def handle(self, write_seed, **options):
        snapshot, versions = denver.download()
        values, blocks = prepare(denver.CODE, snapshot)
        if write_seed:
            write_seed.write_bytes(gzip.compress(values["snapshot"], mtime=0))
        report = dict(
            versions=versions,
            blocks=len(blocks),
            scheduled=sum("sweeping" in b.map_details for b in blocks),
            citywide=sum(snapshot["citywide"]["categories"].values()),
        )
        self.stdout.write(json.dumps(report, indent=2))
