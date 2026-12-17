from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("core", "0026_syracuse_pending")]
    operations = [
        migrations.AddField(
            model_name="city",
            name="import_status",
            field=models.CharField(blank=True, editable=False, max_length=255),
        ),
    ]
