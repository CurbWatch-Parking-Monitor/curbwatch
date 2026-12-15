from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("core", "0019_social_push")]
    operations = [
        migrations.AlterField(
            model_name="city", name="coverage_start", field=models.DateField(null=True)
        ),
        migrations.AlterField(
            model_name="city", name="coverage_end", field=models.DateField(null=True)
        ),
    ]
