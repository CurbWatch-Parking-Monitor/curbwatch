import django.utils.timezone
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("core", "0004_nearby_and_delivery")]

    operations = [
        migrations.CreateModel(
            name="TaskRun",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("task_id", models.CharField(db_index=True, max_length=255)),
                ("task", models.CharField(max_length=255)),
                ("queue", models.CharField(max_length=128)),
                ("worker", models.CharField(max_length=255)),
                ("state", models.CharField(choices=[("running", "Running"), ("success", "Success"), ("failed", "Failed"), ("retry", "Retry scheduled"), ("skipped", "Skipped"), ("interrupted", "Completion unknown")], db_index=True, default="running", max_length=16)),
                ("started_at", models.DateTimeField(db_index=True, default=django.utils.timezone.now)),
                ("finished_at", models.DateTimeField(null=True)),
                ("error_type", models.CharField(blank=True, max_length=128)),
                ("summary", models.CharField(blank=True, max_length=255)),
            ],
            options={"verbose_name": "Celery run", "ordering": ["-started_at", "-id"]},
        ),
        migrations.AlterModelOptions(name="block", options={"verbose_name": "street block"}),
        migrations.AlterModelOptions(name="city", options={"verbose_name_plural": "cities"}),
        migrations.AlterModelOptions(name="delivery", options={"verbose_name_plural": "deliveries"}),
        migrations.AlterModelOptions(name="publicviolation", options={"verbose_name": "public violation"}),
        migrations.AlterModelOptions(name="pushdevice", options={"verbose_name": "push device"}),
        migrations.AlterModelOptions(name="stay", options={"ordering": ["-start", "-id"], "verbose_name": "parking stay"}),
        migrations.AlterModelOptions(name="ticket", options={"ordering": ["-updated_at", "id"], "verbose_name": "vehicle ticket"}),
        migrations.AlterModelOptions(name="vehicle", options={"ordering": ["-confirmed_at", "id"], "verbose_name": "monitored vehicle"}),
    ]
