import gzip
import json
from datetime import date
from pathlib import Path

from django.core.management.base import BaseCommand

from core.providers import montgomery
from core.public_imports import montgomery_download
from core.snapshots import prepare


class Command(BaseCommand):
    help = (
        "Verify the county archive and downtown Bethesda map without publishing or checking plates."
    )

    def add_arguments(self, parser):
        parser.add_argument("--write-seed", type=Path, metavar="FILE.json.gz")

    def handle(self, write_seed, **options):
        batch = montgomery_download()
        snapshot, report = montgomery.build(
            batch.streets,
            batch.rows,
            date.fromisoformat(batch.state["map_start"]),
            batch.end,
            batch.state["versions"],
        )
        values, _ = prepare(montgomery.CODE, snapshot)
        if write_seed:
            write_seed.write_bytes(gzip.compress(values["snapshot"], mtime=0))
        self.stdout.write(json.dumps(report | {"summary": values["summary"]}, indent=2))
