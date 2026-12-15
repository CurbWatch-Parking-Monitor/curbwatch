from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("core", "0012_vehicle_lookup_indexes")]

    operations = [
        migrations.AddField(
            model_name=model,
            name=name,
            field=models.CharField(max_length=64, null=True, blank=True, editable=False),
        )
        for model in ("publicviolation", "ticket")
        for name in ("badge_number", "officer_id")
    ]
