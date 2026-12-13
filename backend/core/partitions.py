"""Monthly archive partitions. No retention or automatic partition removal."""

from django.db import connection, transaction

PARENT = "public.core_publicviolation"


def lock_partition_set(cursor):
    # Serialize pg_partman DDL from maintenance and historical city backfills.
    cursor.execute("SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))", [PARENT])


def prepare_months(cursor):
    lock_partition_set(cursor)
    # Backfills can precede the oldest existing city. Only null dates should
    # reach the default partition, never rows for a known month.
    cursor.execute(
        """
        SELECT partman.create_partition_time(%s, array_agg(month ORDER BY month))
        FROM (SELECT DISTINCT date_trunc('month', issued_on::timestamptz) AS month
              FROM incoming WHERE issued_on IS NOT NULL) m HAVING count(*) > 0
    """,
        [PARENT],
    )


@transaction.atomic
def maintain_archive():
    with connection.cursor() as cursor:
        lock_partition_set(cursor)
        cursor.execute(
            "SELECT partman.run_maintenance(p_parent_table := %s, p_jobmon := false)", [PARENT]
        )
