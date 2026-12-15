import json
import os
from pathlib import Path
from urllib.parse import quote

from .monitoring import configure_sentry

configure_sentry()

BASE_DIR = Path(__file__).resolve().parent.parent
SECRET_KEY = os.environ["SECRET_KEY"]
ALLOWED_HOSTS = os.environ.get("ALLOWED_HOSTS", "localhost,127.0.0.1").split(",")
DEBUG = False
TIME_ZONE = "UTC"
USE_TZ = True
DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"
ROOT_URLCONF = "config.urls"
STATIC_URL = "/static/"
STATIC_ROOT = BASE_DIR / "static"
# Only the standalone web assets belong here. Keep /static/ for Django admin.
WHITENOISE_ROOT = BASE_DIR.parent / "landing"
WHITENOISE_INDEX_FILE = "index.html"
SESSION_COOKIE_SECURE = CSRF_COOKIE_SECURE = True
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")
INSTALLED_APPS = [
    "config.admin.CurbWatchAdminConfig",
    "django.contrib.auth",
    "django.contrib.contenttypes",
    "django.contrib.sessions",
    "django.contrib.messages",
    "django.contrib.staticfiles",
    "django.contrib.gis",
    "rest_framework",
    "drf_spectacular",
    "core",
]
MIDDLEWARE = [
    "config.monitoring.request_metrics",
    "django.middleware.security.SecurityMiddleware",
    "core.cache_policy.prevent_private_caching",
    "whitenoise.middleware.WhiteNoiseMiddleware",
    "django.contrib.sessions.middleware.SessionMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    "django.contrib.messages.middleware.MessageMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
]
TEMPLATES = [
    {
        "BACKEND": "django.template.backends.django.DjangoTemplates",
        "DIRS": [BASE_DIR / "templates"],
        "APP_DIRS": True,
        "OPTIONS": {
            "context_processors": [
                "django.template.context_processors.request",
                "django.contrib.auth.context_processors.auth",
                "django.contrib.messages.context_processors.messages",
            ]
        },
    }
]
DATABASES = {
    "default": {
        "ENGINE": "django.contrib.gis.db.backends.postgis",
        "HOST": "db",
        "NAME": "curbwatch",
        "USER": os.getenv("DB_USER", "curbwatch"),
        "PASSWORD": os.environ["DB_PASSWORD"],
        "CONN_MAX_AGE": 60,
        "CONN_HEALTH_CHECKS": True,
    }
}
CACHES = {
    "default": {
        "BACKEND": "django.core.cache.backends.redis.RedisCache",
        "LOCATION": "redis://redis:6379/0",
    }
}
AUTH_USER_MODEL = "core.User"
AUTH_PASSWORD_VALIDATORS = [
    {"NAME": "django.contrib.auth.password_validation." + name}
    for name in (
        "UserAttributeSimilarityValidator",
        "MinimumLengthValidator",
        "CommonPasswordValidator",
        "NumericPasswordValidator",
    )
]
REST_FRAMEWORK = {
    "DEFAULT_AUTHENTICATION_CLASSES": ["core.auth.BearerAuthentication"],
    "DEFAULT_PERMISSION_CLASSES": ["rest_framework.permissions.IsAuthenticated"],
    "DEFAULT_RENDERER_CLASSES": ["rest_framework.renderers.JSONRenderer"],
    "DEFAULT_PARSER_CLASSES": ["rest_framework.parsers.JSONParser"],
    "DEFAULT_SCHEMA_CLASS": "drf_spectacular.openapi.AutoSchema",
    "DEFAULT_THROTTLE_CLASSES": ["rest_framework.throttling.ScopedRateThrottle"],
    "DEFAULT_THROTTLE_RATES": {
        "auth": "10/min",
        "analytics": "30/min",
        "vehicles": "10/hour",
        "court_lookup": "10/hour",
        "web_reminders": "60/hour",
        "private": "120/min",
        "push_test": "3/min",
        "public": "180/min",
    },
    "NUM_PROXIES": 1,
    "DEFAULT_PAGINATION_CLASS": "rest_framework.pagination.PageNumberPagination",
    "PAGE_SIZE": 50,
}
SPECTACULAR_SETTINGS = {
    "TITLE": "CurbWatch",
    "VERSION": "1.0.0",
    "SERVE_INCLUDE_SCHEMA": False,
    "COMPONENT_SPLIT_REQUEST": True,
    "ENUM_NAME_OVERRIDES": {
        "FriendshipState": ["sent", "received", "friends"],
        "MembershipState": ["invited", "joined", "owner"],
        "ChallengeState": ["invited", "scheduled", "active", "finished", "incomplete"],
        "ChallengeKind": ["ticket_free_month", "streak_race"],
        "GarageKind": ["car", "plate"],
        "SharedMetric": "core.friends.sharing.METRICS",
        "GroupMetric": ["counts", "fines", "payments", "streaks", "categories", "badges"],
    },
}
CELERY_BROKER_URL = (
    "amqp://curbwatch:" + quote(os.environ["BROKER_PASSWORD"], safe="") + "@broker:5672//"
)
CELERY_TASK_IGNORE_RESULT = True
CELERY_TASK_DEFAULT_QUEUE = "checks"
CELERY_WORKER_PREFETCH_MULTIPLIER = 1
CELERY_TASK_SOFT_TIME_LIMIT = 1500
CELERY_TASK_TIME_LIMIT = 1560
CELERY_BEAT_SCHEDULE = {
    "friends-activity": {
        "task": "core.tasks.social_activity",
        "schedule": 3600.0,
        "options": {"expires": 3500},
    },
    "archive-partitions": {
        "task": "core.tasks.maintain_partitions",
        "schedule": 86400.0,
        "options": {"queue": "imports", "expires": 86400},
    },
    "dispatch": {"task": "core.tasks.dispatch", "schedule": 60.0, "options": {"expires": 55}},
}
SYNC_PUBLIC = os.getenv("SYNC_PUBLIC", "true").lower() == "true"
ENABLE_CHECKS = os.getenv("ENABLE_CHECKS", "true").lower() == "true"
ENABLE_NYC_CHECKS = os.getenv("ENABLE_NYC_CHECKS", "true").lower() == "true"
ENABLE_DC_CHECKS = os.getenv("ENABLE_DC_CHECKS", "true").lower() == "true"
ENABLE_MONTGOMERY_CHECKS = os.getenv("ENABLE_MONTGOMERY_CHECKS", "true").lower() == "true"

ENABLE_BALTIMORE_CHECKS = os.getenv("ENABLE_BALTIMORE_CHECKS", "true").lower() == "true"
# Only enable issuers whose agreement permits recurring Passport API access.
PASSPORT_ENABLED_CITIES = frozenset(
    code.strip() for code in os.getenv("PASSPORT_ENABLED_CITIES", "").split(",") if code.strip()
)

# Only the delivery worker receives the actual provider credentials.
MAIL_ENABLED = os.getenv("MAIL_ENABLED", "false").lower() == "true"
DEFAULT_FROM_EMAIL = "CurbWatch <notifications@curbwatch.io>"
EMAIL_HOST = "smtp-relay.brevo.com"
EMAIL_PORT = 587
EMAIL_USE_TLS = True
EMAIL_TIMEOUT = 10
EMAIL_HOST_USER = os.getenv("BREVO_SMTP_LOGIN", "")
EMAIL_HOST_PASSWORD = os.getenv("BREVO_SMTP_KEY", "")
APNS_BUNDLE_ID = os.getenv("APNS_BUNDLE_ID", "com.curbwatch.app")
APNS_SANDBOX = os.getenv("APNS_SANDBOX", "true").lower() == "true"
APNS_PRIVATE_KEY = os.getenv("APNS_PRIVATE_KEY", "").replace("\\n", "\n")
APNS_KEY_ID = os.getenv("APNS_KEY_ID", "")
APNS_TEAM_ID = os.getenv("APNS_TEAM_ID", "")
FCM_CREDENTIALS = json.loads(os.getenv("FCM_SERVICE_ACCOUNT_JSON") or "{}")
PUSH_PLATFORMS = [
    name
    for name, flag in [("ios", "APNS_ENABLED"), ("android", "FCM_ENABLED")]
    if os.getenv(flag, "false").lower() == "true"
]
CELERY_BEAT_SCHEDULE["deliver"] = {
    "task": "core.tasks.deliver",
    "schedule": 5.0,
    "options": {"queue": "delivery", "expires": 5},
}

WEB_PUSH_PUBLIC_KEY = os.getenv("WEB_PUSH_PUBLIC_KEY", "")
WEB_PUSH_PRIVATE_KEY = os.getenv("WEB_PUSH_PRIVATE_KEY", "")
WEB_PUSH_SUBJECT = os.getenv("WEB_PUSH_SUBJECT", "mailto:hello@curbwatch.io")
if WEB_PUSH_PUBLIC_KEY:
    PUSH_PLATFORMS.append("web")

if os.getenv("DELIVERY_WORKER") == "true":
    from django.core.exceptions import ImproperlyConfigured

    if WEB_PUSH_PUBLIC_KEY and not WEB_PUSH_PRIVATE_KEY:
        raise ImproperlyConfigured("Missing Web Push private key.")

    if MAIL_ENABLED and not (EMAIL_HOST_USER and EMAIL_HOST_PASSWORD):
        raise ImproperlyConfigured("Set BREVO_SMTP_LOGIN and BREVO_SMTP_KEY for mail.")
    if "ios" in PUSH_PLATFORMS and not all(
        (APNS_PRIVATE_KEY, APNS_TEAM_ID, APNS_KEY_ID, APNS_BUNDLE_ID)
    ):
        raise ImproperlyConfigured("Incomplete APNs credentials.")
    if "android" in PUSH_PLATFORMS and not all(
        FCM_CREDENTIALS.get(k) for k in ("private_key", "project_id", "client_email", "token_uri")
    ):
        raise ImproperlyConfigured("Incomplete FCM_SERVICE_ACCOUNT_JSON.")

# Origins are fixed by the operator, never derived from forwarded headers.
API_ORIGIN = os.getenv("API_ORIGIN", "https://api.curbwatch.io").rstrip("/")
MCP_ORIGIN = os.getenv("MCP_ORIGIN", API_ORIGIN).rstrip("/")
WEB_ORIGIN = os.getenv("WEB_ORIGIN", "https://app.curbwatch.io").rstrip("/")
WEB_PORT = int(os.getenv("WEB_PORT", "8088"))
DEVELOPER_API = os.getenv("DEVELOPER_API", "true").lower() == "true"
DEVELOPER_MCP = os.getenv("DEVELOPER_MCP", "true").lower() == "true"
DEVELOPER_HOOKS = os.getenv("DEVELOPER_HOOKS", "true").lower() == "true"
DEVELOPER_CHECKS = os.getenv("DEVELOPER_CHECKS", "true").lower() == "true"
DEVELOPER_CHECK_CITIES = os.getenv("DEVELOPER_CHECK_CITIES", "*").split(",")
DEVELOPER_DAILY_CHECKS = int(os.getenv("DEVELOPER_DAILY_CHECKS", "100"))
CELERY_BEAT_SCHEDULE["developer-delivery"] = {
    "task": "core.tasks.developer_delivery",
    "schedule": 5.0,
    "options": {"queue": "webhooks", "expires": 5},
}
