from django.db import migrations


class Migration(migrations.Migration):
    # Independent field edits from the admin actions and ticket-only issuers.
    dependencies = [
        ("core", "0020_admin_run_requests"),
        ("core", "0020_ticket_only_cities"),
    ]

    operations = []
