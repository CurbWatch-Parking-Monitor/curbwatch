import django.db.models.deletion
from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("core", "0014_ticket_leaderboards"),
    ]

    operations = [
        migrations.CreateModel(
            name="PlateActivity",
            fields=[
                (
                    "id",
                    models.BigAutoField(
                        auto_created=True, primary_key=True, serialize=False, verbose_name="ID"
                    ),
                ),
                (
                    "kind",
                    models.CharField(
                        choices=[
                            ("add", "Added registration"),
                            ("stop", "Stopped registration"),
                            ("lookup", "Unmonitored lookup"),
                        ],
                        max_length=8,
                    ),
                ),
                ("digest", models.CharField(blank=True, editable=False, max_length=64)),
                ("occurred_at", models.DateTimeField(db_index=True)),
                (
                    "user",
                    models.ForeignKey(
                        on_delete=django.db.models.deletion.CASCADE, to=settings.AUTH_USER_MODEL
                    ),
                ),
            ],
            options={
                "indexes": [
                    models.Index(fields=["user", "occurred_at"], name="plate_activity_window")
                ],
            },
        ),
        migrations.CreateModel(
            name="PlateReview",
            fields=[
                (
                    "id",
                    models.BigAutoField(
                        auto_created=True, primary_key=True, serialize=False, verbose_name="ID"
                    ),
                ),
                (
                    "reason",
                    models.CharField(
                        choices=[
                            ("churn", "Repeated additions and stops"),
                            ("additions", "Many different plates added"),
                            ("lookups", "Many different unmonitored plates checked"),
                        ],
                        max_length=12,
                    ),
                ),
                ("flagged_at", models.DateTimeField(db_index=True)),
                ("reviewed_at", models.DateTimeField(null=True)),
                ("additions", models.PositiveIntegerField()),
                ("stops", models.PositiveIntegerField()),
                ("distinct_added", models.PositiveIntegerField()),
                ("distinct_checked", models.PositiveIntegerField()),
                (
                    "user",
                    models.ForeignKey(
                        on_delete=django.db.models.deletion.CASCADE, to=settings.AUTH_USER_MODEL
                    ),
                ),
            ],
            options={
                "ordering": ["-flagged_at"],
                "constraints": [
                    models.UniqueConstraint(
                        fields=("user", "reason"), name="one_plate_review_per_reason"
                    )
                ],
            },
        ),
    ]
