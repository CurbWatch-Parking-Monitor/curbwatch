import json

from django.core.management.base import BaseCommand, CommandError
from django.db import connection

from core.providers import IMPORTERS


class Command(BaseCommand):
    help = "Read a city's last published ticket rankings from the reporting tables."

    def add_arguments(self, parser):
        parser.add_argument("code", choices=sorted(IMPORTERS))
        parser.add_argument("ranking", choices=["issuers", "most-ticketed", "least-ticketed"])
        parser.add_argument("--period", choices=["day", "week", "month", "all"], default="week")
        parser.add_argument("--limit", type=int, default=10)

    def handle(self, code, ranking, period, limit, **options):
        if limit < 1:
            raise CommandError("--limit must be positive")
        board = "issuers" if ranking == "issuers" else "streets"
        rank = "fewest_rank" if ranking == "least-ticketed" else "most_rank"
        with connection.cursor() as cursor:
            cursor.execute(
                f"""
                SELECT {rank}, kind, label, tickets, starts_on, ends_on
                FROM core_ticket_leaderboard
                WHERE city_id=%s AND board=%s AND period=%s
                ORDER BY {rank}, kind, label LIMIT %s
                """,
                [code, board, period, limit],
            )
            rows = cursor.fetchall()
        self.stdout.write(
            json.dumps(
                dict(
                    city=code,
                    ranking=ranking,
                    period=period,
                    starts_on=rows[0][4].isoformat() if rows else None,
                    ends_on=rows[0][5].isoformat() if rows else None,
                    results=[
                        dict(rank=position, kind=kind, label=label, tickets=n)
                        for position, kind, label, n, *_ in rows
                    ],
                ),
                indent=2,
                ensure_ascii=False,
            )
        )
