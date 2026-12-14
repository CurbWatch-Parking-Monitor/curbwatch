from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("core", "0005_admin_inspection")]

    operations = [
        migrations.AddField(
            model_name="vehicle",
            name="license_type",
            field=models.CharField(blank=True, default="", max_length=3),
        ),
        migrations.AddField(
            model_name="vehicle",
            name="source_updated_at",
            field=models.DateTimeField(blank=True, null=True),
        ),
        migrations.RemoveConstraint(model_name="vehicle", name="unique_user_vehicle"),
        migrations.AddConstraint(
            model_name="vehicle",
            constraint=models.UniqueConstraint(
                fields=("user", "city", "state", "plate", "license_type"),
                name="unique_user_vehicle",
            ),
        ),
    ]
