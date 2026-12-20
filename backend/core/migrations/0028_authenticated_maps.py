from django.db import migrations, models


def backfill(apps, schema_editor):
    # Older monthly masks lack the absolute counts needed for withdrawals.
    apps.get_model("core", "ActivitySlice").objects.all().delete()
    from django.db import transaction

    from core.atlas import rebuild_blocks
    from core.models import City

    for code in City.objects.filter(coverage_end__isnull=False).values_list("code", flat=True):
        with transaction.atomic():
            city = (
                City.objects.select_for_update()
                .defer("snapshot", "archive_state", "ticket_status_lookback_days")
                .get(pk=code)
            )
            rebuild_blocks(city)


class Migration(migrations.Migration):
    dependencies = [("core", "0027_city_import_status")]
    operations = [
        migrations.AddField(
            "block",
            "source_key",
            models.CharField(max_length=256, default="", db_index=True, editable=False),
        ),
        migrations.CreateModel(
            name="MapChange",
            fields=[
                (
                    "id",
                    models.BigAutoField(
                        auto_created=True, primary_key=True, serialize=False, verbose_name="ID"
                    ),
                ),
                ("added", models.BooleanField()),
                ("feature", models.JSONField()),
                ("city", models.ForeignKey(on_delete=models.CASCADE, to="core.city")),
            ],
        ),
        migrations.CreateModel(
            name="MapFile",
            fields=[
                ("digest", models.CharField(max_length=64, primary_key=True, serialize=False)),
                ("payload", models.BinaryField()),
                ("created", models.DateTimeField(auto_now_add=True)),
            ],
        ),
        migrations.AddField("block", "evidence", models.JSONField(default=dict, editable=False)),
        migrations.AddField(
            "block",
            "group",
            models.CharField(db_index=True, default="", editable=False, max_length=64),
        ),
        migrations.AddField("block", "windows", models.BinaryField(default=bytes)),
        migrations.AddField("city", "atlas", models.JSONField(default=dict, editable=False)),
        *[
            migrations.AddField("city", field, models.DateTimeField(null=True, editable=False))
            for field in ("recompute_requested_at", "recompute_queued_at", "recomputed_at")
        ],
        migrations.RunPython(backfill, migrations.RunPython.noop),
    ]
