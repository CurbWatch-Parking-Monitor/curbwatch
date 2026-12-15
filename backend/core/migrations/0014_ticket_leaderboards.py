"""Internal reporting tables. Populate separately from schema changes."""

from django.db import migrations

FORWARD = """
CREATE TABLE core_ticket_daily (
    city_id varchar(50) NOT NULL REFERENCES core_city(code) ON DELETE CASCADE,
    issued_on date NOT NULL,
    kind text NOT NULL,
    label text NOT NULL,
    tickets integer NOT NULL CHECK (tickets > 0),
    PRIMARY KEY (city_id, issued_on, kind, label)
);
CREATE INDEX ticket_daily_coverage ON core_ticket_daily(city_id, issued_on)
    INCLUDE (tickets) WHERE kind = 'total';

CREATE TABLE core_ticket_totals (
    city_id varchar(50) NOT NULL REFERENCES core_city(code) ON DELETE CASCADE,
    kind text NOT NULL,
    label text NOT NULL,
    tickets bigint NOT NULL CHECK (tickets >= 0),
    PRIMARY KEY (city_id, kind, label)
);

CREATE TABLE core_ticket_leaderboard (
    city_id varchar(50) NOT NULL REFERENCES core_city(code) ON DELETE CASCADE,
    board text NOT NULL,
    period text NOT NULL,
    starts_on date NOT NULL,
    ends_on date NOT NULL,
    kind text NOT NULL,
    label text NOT NULL,
    tickets bigint NOT NULL,
    most_rank bigint NOT NULL,
    fewest_rank bigint NOT NULL,
    PRIMARY KEY (city_id, board, period, kind, label)
);
CREATE INDEX ticket_leaders_most
    ON core_ticket_leaderboard(city_id, board, period, most_rank, kind, label);
CREATE INDEX ticket_leaders_fewest
    ON core_ticket_leaderboard(city_id, board, period, fewest_rank, kind, label)
    WHERE board = 'streets';
"""


class Migration(migrations.Migration):
    dependencies = [("core", "0013_ticket_issuer_identifiers")]
    operations = [
        migrations.RunSQL(
            FORWARD,
            "DROP TABLE core_ticket_leaderboard, core_ticket_totals, core_ticket_daily",
        )
    ]
