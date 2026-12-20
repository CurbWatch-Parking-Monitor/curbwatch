import hashlib
import uuid

from django.contrib.auth.models import AbstractUser, BaseUserManager
from django.contrib.gis.db import models
from django.core.validators import MinValueValidator
from django.db.models.functions import Lower
from django.utils import timezone


class UserManager(BaseUserManager):
    def create_user(self, email, password=None, **fields):
        if not email or not fields.get("first_name") or not fields.get("last_name"):
            raise ValueError("Email, first and last name are required.")
        user = self.model(email=email.strip().lower(), **fields)
        user.set_password(password)
        user.save(using=self._db)
        return user

    def create_superuser(self, email, password, **fields):
        return self.create_user(email, password, is_staff=True, is_superuser=True, **fields)

    def get_by_natural_key(self, username):
        return self.get(email=username.strip().lower())


class SignupChallenge(models.Model):
    # The pending registration contains no password, profile or plaintext address.
    address_key = models.CharField(max_length=64, primary_key=True)
    nonce = models.UUIDField(default=uuid.uuid4, editable=False)
    created_at = models.DateTimeField(default=timezone.now, db_index=True)
    failures = models.PositiveSmallIntegerField(default=0)
    # Only the delivery worker has SMTP credentials. Erase the encrypted
    # destination on handoff. A null due date means there is no pending mail.
    recipient = models.BinaryField(default=bytes)
    due = models.DateTimeField(null=True, db_index=True)
    attempts = models.PositiveSmallIntegerField(default=0)


class User(AbstractUser):
    username = None
    email = models.EmailField(unique=True)
    verified_email_digest = models.CharField(max_length=64, default="", editable=False)
    first_name = models.CharField(max_length=150)
    last_name = models.CharField(max_length=150)
    USERNAME_FIELD = "email"
    REQUIRED_FIELDS = ["first_name", "last_name"]
    objects = UserManager()

    class Meta:
        constraints = [models.UniqueConstraint(Lower("email"), name="unique_normalized_email")]

    @property
    def email_digest(self):
        return hashlib.sha256(self.email.encode()).hexdigest()

    @property
    def email_verified(self):
        # Proof belongs to the address, even if an update bypasses save().
        return self.verified_email_digest == self.email_digest

    def save(self, *args, **kwargs):
        self.email = self.email.strip().lower()
        fields = kwargs.get("update_fields")
        if (
            (fields is None or "email" in fields)
            and self.verified_email_digest
            and not self.email_verified
        ):
            self.verified_email_digest = ""
            if fields is not None:
                kwargs["update_fields"] = {*fields, "verified_email_digest"}
        super().save(*args, **kwargs)


class AnalyticsSubject(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    user = models.OneToOneField(User, on_delete=models.CASCADE)


class AnalyticsEvent(models.Model):
    subject = models.ForeignKey(AnalyticsSubject, on_delete=models.CASCADE)
    event_key = models.CharField(max_length=64)
    session_key = models.CharField(max_length=64)
    sequence = models.PositiveIntegerField()
    occurred_at = models.DateTimeField(db_index=True)
    received_at = models.DateTimeField(auto_now_add=True, db_index=True)
    surface = models.CharField(max_length=8)
    name = models.CharField(max_length=40)
    version = models.PositiveSmallIntegerField()
    data = models.JSONField()

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["subject", "event_key"], name="analytics_event_once"),
            models.UniqueConstraint(
                fields=["subject", "session_key", "sequence"], name="analytics_sequence_once"
            ),
        ]
        indexes = [
            models.Index(fields=["subject", "occurred_at"], name="analytics_subject_time"),
            models.Index(fields=["name", "occurred_at"], name="analytics_event_time"),
        ]


class AnalyticsReport(models.Model):
    """Permission for aggregate reports. There are no stored report rows."""

    class Meta:
        managed = False
        default_permissions = ("view",)


class Session(models.Model):
    def __str__(self):
        # The default representation exposes the digest in admin cascade previews.
        return "Browser session" if self.browser else "Mobile session"

    digest = models.CharField(max_length=64, primary_key=True)
    browser = models.BooleanField(default=False)
    user = models.ForeignKey(User, on_delete=models.CASCADE)
    password_tag = models.CharField(max_length=64)
    expires_at = models.DateTimeField(db_index=True)


class Refreshable(models.Model):
    next_check = models.DateTimeField(default=timezone.now, db_index=True)
    last_success = models.DateTimeField(null=True)
    failures = models.PositiveIntegerField(default=0)
    lease = models.UUIDField(null=True)
    # A one-off request survives worker leases, retries and partial archive batches.
    admin_requested_at = models.DateTimeField(null=True, editable=False)

    class Meta:
        abstract = True


class City(Refreshable):
    code = models.SlugField(primary_key=True)
    state = models.CharField(max_length=2, db_index=True)
    name = models.CharField(max_length=150)
    timezone = models.CharField(max_length=64)
    ticket_status_lookback_days = models.PositiveSmallIntegerField(
        null=True,
        blank=True,
        validators=[MinValueValidator(1)],
        help_text="Local issue dates to refresh, including today. Leave blank to skip status updates. New tickets are always imported.",
    )
    # A monitoring-only issuer has no map publication or coverage dates.
    coverage_start = models.DateField(null=True)
    coverage_end = models.DateField(null=True)
    weeks = models.PositiveIntegerField()
    generated_at = models.DateTimeField()
    revision = models.CharField(max_length=64)
    snapshot = models.BinaryField()
    summary = models.JSONField()
    # Replaced atomically alongside the public seven-day leaderboard.
    weekly_street_facts = models.JSONField(default=list, db_default=[], editable=False)
    atlas = models.JSONField(default=dict, editable=False)
    recompute_requested_at = models.DateTimeField(null=True, editable=False)
    recompute_queued_at = models.DateTimeField(null=True, editable=False)
    recomputed_at = models.DateTimeField(null=True, editable=False)
    archive_state = models.JSONField(default=dict, editable=False)
    import_status = models.CharField(max_length=255, blank=True, editable=False)

    class Meta:
        verbose_name_plural = "cities"
        constraints = [
            models.CheckConstraint(
                condition=models.Q(ticket_status_lookback_days__gt=0),
                name="positive_ticket_status_lookback",
            )
        ]

    def __str__(self):
        return self.code


class ActivitySlice(models.Model):
    """Disposable map totals for a calendar month or a clipped boundary month."""

    city = models.ForeignKey(City, on_delete=models.CASCADE)
    start = models.DateField()
    end = models.DateField()
    totals = models.BinaryField()

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["city", "start"], name="activity_slice_start")
        ]


class Block(models.Model):
    city = models.ForeignKey(City, on_delete=models.CASCADE)
    key = models.CharField(max_length=32)
    street = models.CharField(max_length=180)
    number = models.IntegerField()
    geometry = models.MultiLineStringField(geography=True, srid=4326)
    tickets = models.PositiveIntegerField()
    slots = models.JSONField()
    map_details = models.JSONField(default=dict)

    def __str__(self):
        return f"{self.number} {self.street}"

    class Meta:
        verbose_name = "street block"
        constraints = [models.UniqueConstraint(fields=["city", "key"], name="unique_city_block")]

    windows = models.BinaryField(default=bytes)
    group = models.CharField(max_length=64, default="", db_index=True, editable=False)
    evidence = models.JSONField(default=dict, editable=False)
    source_key = models.CharField(max_length=256, default="", db_index=True, editable=False)


class MapChange(models.Model):
    city = models.ForeignKey(City, on_delete=models.CASCADE)
    added = models.BooleanField()
    feature = models.JSONField()


class MapFile(models.Model):
    digest = models.CharField(max_length=64, primary_key=True)
    payload = models.BinaryField()
    created = models.DateTimeField(auto_now_add=True)


class DriverSettings(models.Model):
    user = models.OneToOneField(User, on_delete=models.CASCADE)
    preferences = models.JSONField(default=dict)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        verbose_name_plural = "driver settings"


class GarageCar(models.Model):
    """One garage entry per account and plate, independent of city subscriptions."""

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    user = models.ForeignKey(User, on_delete=models.CASCADE)
    plate = models.CharField(max_length=10)
    state = models.CharField(max_length=2)
    license_type = models.CharField(max_length=3, blank=True)
    name = models.CharField(max_length=80, blank=True)
    revision = models.PositiveIntegerField(default=1)
    # Device lookup history is never trusted as provider data or used to send alerts.
    snapshot = models.JSONField(default=dict)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["updated_at", "id"]
        constraints = [models.UniqueConstraint(fields=["user", "plate"], name="unique_garage_car")]


class Stay(models.Model):
    current = models.BooleanField(default=False)
    display = models.JSONField(default=dict)
    user = models.ForeignKey(User, on_delete=models.PROTECT)
    client_id = models.UUIDField()
    city = models.ForeignKey(City, on_delete=models.PROTECT)
    block_key = models.CharField(max_length=32, blank=True)
    start = models.DateTimeField()
    hours = models.PositiveSmallIntegerField()
    latitude = models.FloatField()
    longitude = models.FloatField()
    location_source = models.CharField(
        max_length=12, choices=[(s, s) for s in ["gps", "blockCenter", "unknown"]]
    )
    left_at = models.DateTimeField(null=True)
    saved_at = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        return f"Stay {self.pk}"

    class Meta:
        verbose_name = "parking stay"
        constraints = [
            models.UniqueConstraint(fields=["user", "client_id"], name="unique_user_stay"),
            models.UniqueConstraint(
                fields=["user"], condition=models.Q(current=True), name="unique_active_stay"
            ),
        ]
        ordering = ["-start", "-id"]


class Vehicle(Refreshable):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    user = models.ForeignKey(User, on_delete=models.CASCADE)
    city = models.ForeignKey(City, on_delete=models.PROTECT)
    plate = models.CharField(max_length=12)
    state = models.CharField(max_length=2)
    license_type = models.CharField(max_length=3, blank=True, default="")
    notifications_enabled = models.BooleanField(default=True)
    # Remember cities already considered even after a driver stops one subscription.
    considered_cities = models.JSONField(default=list, editable=False)
    pending_nyc_type = models.CharField(max_length=3, default="", editable=False)
    source_updated_at = models.DateTimeField(null=True, blank=True)
    confirmed_at = models.DateTimeField(default=timezone.now, editable=False)

    def save(self, *args, **kwargs):
        if self._state.adding and not self.considered_cities:
            from .enrollment import monitoring_cities

            self.considered_cities = monitoring_cities()
        super().save(*args, **kwargs)

    def __str__(self):
        # One plate may have multiple city subscriptions and multiple owners.
        kind = f" {self.license_type}" if self.license_type else ""
        return f"{self.state} {self.plate}{kind} · {self.city_id} · Account {self.user_id}"

    class Meta:
        verbose_name = "monitored vehicle"
        indexes = [
            models.Index(fields=["city", "plate", "state", "license_type"], name="vehicle_lookup"),
            models.Index(
                fields=["lease"], condition=models.Q(lease__isnull=False), name="vehicle_lease"
            ),
        ]
        constraints = [
            models.UniqueConstraint(
                fields=["user", "city", "state", "plate", "license_type"],
                name="unique_user_vehicle",
            )
        ]
        ordering = ["-confirmed_at", "id"]


class ContactSubmission(models.Model):
    """Shared workflow fields only. Each inbox has its own table and permissions."""

    class Status(models.TextChoices):
        NEW = "new", "New"
        REVIEW = "review", "In review"
        RESOLVED = "resolved", "Resolved"
        SPAM = "spam", "Spam"

    reference = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    message = models.TextField(max_length=4000)
    submitted_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.NEW)
    internal_notes = models.TextField(blank=True)

    class Meta:
        abstract = True
        ordering = ["-submitted_at"]

    def __str__(self):
        # Appears in admin logs and recent actions. Never use the message or email here.
        return f"{self._meta.verbose_name.title()} {self.reference}"


class ContactInquiry(ContactSubmission):
    class Topic(models.TextChoices):
        GENERAL = "general", "General question"
        SUPPORT = "support", "Account or app help"
        PRIVACY = "privacy", "Privacy or data request"
        FEEDBACK = "feedback", "Feedback or suggestion"
        OTHER = "other", "Something else"

    topic = models.CharField(max_length=12, choices=Topic.choices)
    email = models.EmailField("reply email")

    class Meta(ContactSubmission.Meta):
        verbose_name_plural = "contact inquiries"


class AbuseReport(ContactSubmission):
    class Category(models.TextChoices):
        MONITORING = "monitoring", "Unwanted vehicle monitoring"
        HARASSMENT = "harassment", "Stalking or harassment"
        ACCOUNT = "account", "Account misuse"
        PRIVACY = "privacy", "Exposure of private information"
        OTHER = "other", "Something else"

    class Ongoing(models.TextChoices):
        YES = "yes", "Yes"
        NO = "no", "No"
        UNSURE = "unsure", "Unsure"

    category = models.CharField(max_length=12, choices=Category.choices)
    ongoing = models.CharField("still happening", max_length=6, choices=Ongoing.choices)
    plate = models.CharField(max_length=18, blank=True)
    state = models.CharField("registration state", max_length=2, blank=True)
    email = models.EmailField("safe reply email", blank=True)


class PlateActivity(models.Model):
    """Short-lived counters independent of a monitored vehicle's lifetime."""

    class Kind(models.TextChoices):
        ADD = "add", "Added registration"
        STOP = "stop", "Stopped registration"
        # Historical activity expires under the existing retention schedule.
        LOOKUP = "lookup", "Unmonitored lookup"

    user = models.ForeignKey(User, on_delete=models.CASCADE)
    kind = models.CharField(max_length=8, choices=Kind.choices)
    digest = models.CharField(max_length=64, blank=True, editable=False)
    occurred_at = models.DateTimeField(db_index=True)

    class Meta:
        indexes = [models.Index(fields=["user", "occurred_at"], name="plate_activity_window")]


class PlateReview(models.Model):
    """Staff review queue. A flag never changes an account's permissions."""

    class Reason(models.TextChoices):
        CHURN = "churn", "Repeated additions and stops"
        ADDITIONS = "additions", "Many different plates added"
        # Retain earlier review reasons until the flags expire.
        LOOKUPS = "lookups", "Many different unmonitored plates checked"

    user = models.ForeignKey(User, on_delete=models.CASCADE)
    reason = models.CharField(max_length=12, choices=Reason.choices)
    flagged_at = models.DateTimeField(db_index=True)
    reviewed_at = models.DateTimeField(null=True)
    additions = models.PositiveIntegerField()
    stops = models.PositiveIntegerField()
    distinct_added = models.PositiveIntegerField()
    distinct_checked = models.PositiveIntegerField()

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["user", "reason"], name="one_plate_review_per_reason")
        ]
        ordering = ["-flagged_at"]

    def __str__(self):
        return f"Account {self.user_id} · {self.get_reason_display()}"


class Ticket(models.Model):
    public_id = models.UUIDField(default=uuid.uuid4, unique=True, editable=False)
    vehicle = models.ForeignKey(Vehicle, on_delete=models.CASCADE)
    number = models.CharField(max_length=80)
    badge_number = models.CharField(max_length=64, null=True, blank=True, editable=False)
    officer_id = models.CharField(max_length=64, null=True, blank=True, editable=False)
    details = models.JSONField()
    updated_at = models.DateTimeField(auto_now=True)

    def __str__(self):
        return f"{self.number} · {self.vehicle}"

    class Meta:
        verbose_name = "vehicle ticket"
        constraints = [
            models.UniqueConstraint(fields=["vehicle", "number"], name="unique_vehicle_ticket")
        ]
        ordering = ["-updated_at", "id"]


class Notification(models.Model):
    def __str__(self):
        return f"{self.event.title()} · Ticket #{self.ticket_id} · Notification #{self.pk}"

    ticket = models.ForeignKey(Ticket, on_delete=models.CASCADE)
    event = models.CharField(max_length=16)
    created_at = models.DateTimeField(auto_now_add=True)
    read_at = models.DateTimeField(null=True)

    class Meta:
        ordering = ["-created_at", "-id"]


class PublicViolation(models.Model):
    """Latest public feature per municipal ticket, independent of private account data."""

    city = models.ForeignKey(City, on_delete=models.PROTECT)
    ticket_number = models.TextField()
    badge_number = models.CharField(max_length=64, null=True, blank=True, editable=False)
    officer_id = models.CharField(max_length=64, null=True, blank=True, editable=False)
    issued_on = models.DateField(null=True)
    status = models.TextField(null=True)
    feature = models.JSONField()
    in_feed = models.BooleanField(default=True)
    first_seen = models.DateTimeField(default=timezone.now)
    updated_at = models.DateTimeField(default=timezone.now)

    def __str__(self):
        return self.ticket_number

    class Meta:
        verbose_name = "public violation"
        constraints = [
            models.UniqueConstraint(fields=["city", "ticket_number"], name="public_city_ticket")
        ]
        indexes = [models.Index(fields=["city", "issued_on"], name="public_city_day")]


class PushDevice(models.Model):
    session = models.OneToOneField(Session, on_delete=models.CASCADE)
    platform = models.CharField(
        max_length=8, choices=[("ios", "iOS"), ("android", "Android"), ("web", "Web")]
    )
    token = models.TextField()
    updated_at = models.DateTimeField(auto_now=True)

    def __str__(self):
        return f"{self.get_platform_display()} device {self.pk}"

    class Meta:
        verbose_name = "push device"
        constraints = [
            models.UniqueConstraint(fields=["platform", "token"], name="unique_push_address")
        ]


class ParkingReminder(models.Model):
    """Temporary browser alerts, independent of accounts and saved stays."""

    subscription_id = models.CharField(max_length=64, db_index=True)
    subscription = models.JSONField()
    event = models.CharField(max_length=12)
    due = models.DateTimeField(db_index=True)
    attempts = models.PositiveSmallIntegerField(default=0)


class PasswordChallenge(models.Model):
    user = models.OneToOneField(User, on_delete=models.CASCADE)
    nonce = models.UUIDField(default=uuid.uuid4)
    expires_at = models.DateTimeField()
    failures = models.PositiveSmallIntegerField(default=0)
    password_tag = models.CharField(max_length=64)


class EmailChallenge(models.Model):
    user = models.OneToOneField(User, on_delete=models.CASCADE)
    email_digest = models.CharField(max_length=64)
    password_tag = models.CharField(max_length=64)
    nonce = models.UUIDField(default=uuid.uuid4)
    requested_at = models.DateTimeField(default=timezone.now)
    expires_at = models.DateTimeField(db_index=True)
    failures = models.PositiveSmallIntegerField(default=0)

    def matches(self, user):
        return (
            self.user_id == user.pk
            and self.email_digest == user.email_digest
            and self.password_tag == user.get_session_auth_hash()
        )

    def usable(self, user, now):
        return (
            self.expires_at > now
            and self.failures < 5
            and not user.email_verified
            and self.matches(user)
        )


class Delivery(models.Model):
    """Persistent outbox. No passwords, one-time codes, plate numbers or GPS coordinates."""

    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    user = models.ForeignKey(User, on_delete=models.CASCADE)
    event = models.CharField(max_length=24)
    notification = models.ForeignKey(Notification, on_delete=models.CASCADE, null=True)
    device = models.ForeignKey(PushDevice, on_delete=models.CASCADE, null=True)
    challenge = models.ForeignKey(PasswordChallenge, on_delete=models.CASCADE, null=True)
    verification = models.ForeignKey(EmailChallenge, on_delete=models.CASCADE, null=True)
    created_at = models.DateTimeField(auto_now_add=True)
    due = models.DateTimeField(default=timezone.now, db_index=True)
    attempts = models.PositiveSmallIntegerField(default=0)
    state = models.CharField(max_length=10, default="pending")

    class Meta:
        verbose_name_plural = "deliveries"


class TaskRun(models.Model):
    class State(models.TextChoices):
        RUNNING = "running"
        SUCCESS = "success"
        FAILED = "failed"
        RETRY = "retry", "Retry scheduled"
        SKIPPED = "skipped"
        INTERRUPTED = "interrupted", "Completion unknown"

    task_id = models.CharField(max_length=255, db_index=True)
    task = models.CharField(max_length=255)
    queue = models.CharField(max_length=128)
    worker = models.CharField(max_length=255)
    state = models.CharField(max_length=16, choices=State, default=State.RUNNING, db_index=True)
    started_at = models.DateTimeField(default=timezone.now, db_index=True)
    finished_at = models.DateTimeField(null=True)
    error_type = models.CharField(max_length=128, blank=True)
    summary = models.CharField(max_length=255, blank=True)

    class Meta:
        ordering = ["-started_at", "-id"]
        verbose_name = "Celery run"

    def __str__(self):
        return f"{self.task} ({self.task_id})"


from .developer import models as developer_models  # noqa: E402,F401
from .friends import models as friend_models  # noqa: E402,F401
