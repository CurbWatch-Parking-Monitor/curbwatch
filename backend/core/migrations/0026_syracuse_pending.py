from django.db import migrations


class Migration(migrations.Migration):
    dependencies = [("core", "0025_email_verification")]

    # Correct saved labels before the next check without notifying drivers
    # or changing the time of the last real ticket update.
    operations = [
        migrations.RunSQL(
            """
            UPDATE core_ticket AS t
            SET details = t.details || '{"status_id": 13, "status": "Adjudication pending"}'::jsonb
            FROM core_vehicle AS v
            WHERE t.vehicle_id = v.id AND v.city_id = 'us-ny-syracuse'
              AND (t.details->'status_id' = '13'::jsonb OR btrim(t.details->>'status_id') = '13')
            """,
            migrations.RunSQL.noop,
        )
    ]
