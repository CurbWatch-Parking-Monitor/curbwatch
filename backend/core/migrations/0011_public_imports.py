import django.db.models.deletion
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("core", "0010_account_storage")]

    operations = [
        migrations.AddField(
            model_name="city",
            name="archive_state",
            field=models.JSONField(default=dict, editable=False),
        ),
        migrations.CreateModel(
            name="ActivitySlice",
            fields=[
                (
                    "id",
                    models.BigAutoField(
                        auto_created=True, primary_key=True, serialize=False, verbose_name="ID"
                    ),
                ),
                ("start", models.DateField()),
                ("end", models.DateField()),
                ("totals", models.BinaryField()),
                (
                    "city",
                    models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, to="core.city"),
                ),
            ],
            options={
                "constraints": [
                    models.UniqueConstraint(fields=("city", "start"), name="activity_slice_start")
                ],
            },
        ),
    ]
