from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("core", "0011_public_imports")]

    operations = [
        migrations.AddField(
            model_name="vehicle",
            name="notifications_enabled",
            field=models.BooleanField(default=True),
        ),
        migrations.AddIndex(
            model_name="vehicle",
            index=models.Index(
                fields=["city", "plate", "state", "license_type"], name="vehicle_lookup"
            ),
        ),
        migrations.AddIndex(
            model_name="vehicle",
            index=models.Index(
                fields=["lease"], condition=models.Q(lease__isnull=False), name="vehicle_lease"
            ),
        ),
    ]
