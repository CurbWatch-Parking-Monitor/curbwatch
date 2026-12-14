from django.db import migrations


class Migration(migrations.Migration):
    # Keep databases that already ran either branch's migrations upgradeable.
    dependencies = [("core", "0006_nyc_vehicle"), ("core", "0008_developer")]
    operations = []
