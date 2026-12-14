from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("core", "0005_admin_inspection")]
    operations = [
        migrations.AddField(
            model_name="session", name="browser", field=models.BooleanField(default=False)
        ),
        migrations.AlterField(
            model_name="pushdevice",
            name="platform",
            field=models.CharField(
                max_length=8, choices=[("ios", "iOS"), ("android", "Android"), ("web", "Web")]
            ),
        ),
        migrations.CreateModel(
            name="ParkingReminder",
            fields=[
                (
                    "id",
                    models.BigAutoField(
                        auto_created=True, primary_key=True, serialize=False, verbose_name="ID"
                    ),
                ),
                ("subscription_id", models.CharField(max_length=64, db_index=True)),
                ("subscription", models.JSONField()),
                ("event", models.CharField(max_length=12)),
                ("due", models.DateTimeField(db_index=True)),
                ("attempts", models.PositiveSmallIntegerField(default=0)),
            ],
        ),
    ]
