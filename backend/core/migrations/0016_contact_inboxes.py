import uuid
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("core", "0015_plate_activity"),
    ]

    operations = [
        migrations.CreateModel(
            name="AbuseReport",
            fields=[
                (
                    "reference",
                    models.UUIDField(
                        default=uuid.uuid4, editable=False, primary_key=True, serialize=False
                    ),
                ),
                ("message", models.TextField(max_length=4000)),
                ("submitted_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                (
                    "status",
                    models.CharField(
                        choices=[
                            ("new", "New"),
                            ("review", "In review"),
                            ("resolved", "Resolved"),
                            ("spam", "Spam"),
                        ],
                        default="new",
                        max_length=12,
                    ),
                ),
                ("internal_notes", models.TextField(blank=True)),
                (
                    "category",
                    models.CharField(
                        choices=[
                            ("monitoring", "Unwanted vehicle monitoring"),
                            ("harassment", "Stalking or harassment"),
                            ("account", "Account misuse"),
                            ("privacy", "Exposure of private information"),
                            ("other", "Something else"),
                        ],
                        max_length=12,
                    ),
                ),
                (
                    "ongoing",
                    models.CharField(
                        choices=[("yes", "Yes"), ("no", "No"), ("unsure", "Unsure")],
                        max_length=6,
                        verbose_name="still happening",
                    ),
                ),
                ("plate", models.CharField(blank=True, max_length=18)),
                (
                    "state",
                    models.CharField(blank=True, max_length=2, verbose_name="registration state"),
                ),
                (
                    "email",
                    models.EmailField(blank=True, max_length=254, verbose_name="safe reply email"),
                ),
            ],
            options={
                "ordering": ["-submitted_at"],
                "abstract": False,
            },
        ),
        migrations.CreateModel(
            name="ContactInquiry",
            fields=[
                (
                    "reference",
                    models.UUIDField(
                        default=uuid.uuid4, editable=False, primary_key=True, serialize=False
                    ),
                ),
                ("message", models.TextField(max_length=4000)),
                ("submitted_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                (
                    "status",
                    models.CharField(
                        choices=[
                            ("new", "New"),
                            ("review", "In review"),
                            ("resolved", "Resolved"),
                            ("spam", "Spam"),
                        ],
                        default="new",
                        max_length=12,
                    ),
                ),
                ("internal_notes", models.TextField(blank=True)),
                (
                    "topic",
                    models.CharField(
                        choices=[
                            ("general", "General question"),
                            ("support", "Account or app help"),
                            ("privacy", "Privacy or data request"),
                            ("feedback", "Feedback or suggestion"),
                            ("other", "Something else"),
                        ],
                        max_length=12,
                    ),
                ),
                ("email", models.EmailField(max_length=254, verbose_name="reply email")),
            ],
            options={
                "verbose_name_plural": "contact inquiries",
                "ordering": ["-submitted_at"],
                "abstract": False,
            },
        ),
    ]
