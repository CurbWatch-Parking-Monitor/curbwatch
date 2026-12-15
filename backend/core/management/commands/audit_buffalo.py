import gzip
import json
from datetime import date
from pathlib import Path
from time import monotonic

from django.core.management.base import BaseCommand

from core.providers import buffalo
from core.public_imports import buffalo_download
from core.snapshots import prepare


class Command(BaseCommand):
    help = "Audit Buffalo parking summons placement without publishing or checking any plates."

    def add_arguments(self, parser):
        parser.add_argument("--write-seed", type=Path, metavar="FILE.json.gz")

    def handle(self, write_seed, **options):
        started = monotonic()
        batch = buffalo_download()
        first = date.fromisoformat(batch.state["map_start"])
        totals = buffalo.summarize(batch.streets, batch.rows, first, batch.end)
        snapshot, report = buffalo.build(
            batch.streets, totals, first, batch.end, batch.state["versions"]
        )
        values, _ = prepare(buffalo.CODE, snapshot)
        if write_seed:
            write_seed.write_bytes(gzip.compress(values["snapshot"], compresslevel=5, mtime=0))
        report["archive_rows"] = sum(n[0] for n in batch.state["counts"].values())
        report["elapsed_seconds"] = round(monotonic() - started, 1)
        self.stdout.write(json.dumps(report, indent=2))
