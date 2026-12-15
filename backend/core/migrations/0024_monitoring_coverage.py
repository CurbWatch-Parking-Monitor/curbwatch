import django.utils.timezone
from django.db import migrations, models
from django.db.models.functions import Coalesce


def prior_coverage(apps, schema_editor):
    # Older versions did not record individual stops. Preserve choices in
    # locations already serving drivers, while picking up installed locations
    # that have no monitors yet, even if their maps predate the upgrade.
    vehicles = apps.get_model("core", "Vehicle").objects.using(schema_editor.connection.alias)
    established = list(vehicles.order_by("city_id").values_list("city_id", flat=True).distinct())
    vehicles.update(considered_cities=established)
    if "us-ny-new-york-city" not in established:
        cars = apps.get_model("core", "GarageCar").objects.using(schema_editor.connection.alias)
        saved = cars.filter(
            user_id=models.OuterRef("user_id"),
            plate=models.OuterRef("plate"),
            state=models.OuterRef("state"),
        )
        vehicles.update(
            pending_nyc_type=Coalesce(
                models.Subquery(saved.values("license_type")[:1]), models.Value("")
            )
        )


class Migration(migrations.Migration):
    dependencies = [("core", "0023_analytics_report")]

    operations = [
        migrations.AddField(
            model_name="vehicle",
            name="considered_cities",
            field=models.JSONField(default=list, editable=False),
        ),
        migrations.AddField(
            model_name="vehicle",
            name="pending_nyc_type",
            field=models.CharField(default="", editable=False, max_length=3),
        ),
        migrations.AlterField(
            model_name="vehicle",
            name="confirmed_at",
            field=models.DateTimeField(default=django.utils.timezone.now, editable=False),
        ),
        migrations.RunPython(prior_coverage, migrations.RunPython.noop),
    ]
