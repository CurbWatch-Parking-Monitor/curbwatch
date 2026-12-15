from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("core", "0019_social_push")]

    operations = [
        migrations.AddField(
            model_name="city",
            name="admin_requested_at",
            field=models.DateTimeField(editable=False, null=True),
        ),
        migrations.AddField(
            model_name="vehicle",
            name="admin_requested_at",
            field=models.DateTimeField(editable=False, null=True),
        ),
    ]
