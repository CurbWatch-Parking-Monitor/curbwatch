from django.core.validators import MinValueValidator
from django.db import migrations, models


def set_windows(apps, schema_editor):
    cities = apps.get_model("core", "City").objects.using(schema_editor.connection.alias)
    cities.filter(code__in=("us-ny-syracuse", "us-dc-washington", "us-md-baltimore-city")).update(
        ticket_status_lookback_days=120
    )


class Migration(migrations.Migration):
    dependencies = [("core", "0028_authenticated_maps")]
    operations = [
        migrations.AddField(
            model_name="city",
            name="ticket_status_lookback_days",
            field=models.PositiveSmallIntegerField(
                blank=True,
                null=True,
                validators=[MinValueValidator(1)],
                help_text="Local issue dates to refresh, including today. Leave blank to skip status updates. New tickets are always imported.",
            ),
        ),
        migrations.AddConstraint(
            model_name="city",
            constraint=models.CheckConstraint(
                condition=models.Q(ticket_status_lookback_days__gt=0),
                name="positive_ticket_status_lookback",
            ),
        ),
        migrations.RunPython(set_windows, migrations.RunPython.noop),
    ]
