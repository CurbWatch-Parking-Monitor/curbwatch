"""Shared by Django, Celery workers and beat through config.settings."""

import logging
import os

import sentry_sdk
from sentry_sdk.integrations.argv import ArgvIntegration
from sentry_sdk.integrations.celery import CeleryIntegration
from sentry_sdk.integrations.django import DjangoIntegration
from sentry_sdk.integrations.logging import LoggingIntegration
from sentry_sdk.integrations.stdlib import StdlibIntegration


def _application_logs(log, hint):
    # Provider and framework loggers can include URLs, headers and response bodies.
    if log["attributes"].get("logger.name") in {"core.tasks", "core.delivery", "core.monitoring"}:
        return log
    return None


def _filter_error(event, hint):
    # Database errors and provider failures can repeat personal data in their messages.
    # Retain the exception type, source and stack for diagnosis.
    for error in event.get("exception", {}).get("values", []):
        if (
            event.get("environment") == "production"
            or "celery-job" in event.get("extra", {})
            or (error.get("module") or "").startswith(("django.db", "psycopg", "httpx"))
        ):
            error["value"] = "[Filtered]"
    return event


def request_metrics(get_response):
    def middleware(request):
        response = get_response(request)
        if sentry_sdk.is_initialized() and request.path != "/health/":
            sentry_sdk.metrics.count(
                "curbwatch.http.responses", 1, attributes={"status": response.status_code}
            )
        return response

    return middleware


def configure_sentry():
    dsn = os.getenv("SENTRY_DSN", "").strip()
    if not dsn:
        return

    production = os.getenv("SENTRY_ENVIRONMENT") == "production"
    rate = 0.1 if production else 1.0
    sentry_sdk.init(
        dsn=dsn,
        environment="production" if production else "development",
        release=os.getenv("SENTRY_RELEASE") or (None if production else "curbwatch-backend@local"),
        traces_sample_rate=rate,
        profile_session_sample_rate=rate,
        profile_lifecycle="trace",
        # Avoid instrumenting provider HTTP calls (APNs embeds device tokens in paths)
        # and cache keys (which can contain throttle identifiers).
        auto_enabling_integrations=False,
        disabled_integrations=[ArgvIntegration, StdlibIntegration],
        integrations=[
            DjangoIntegration(cache_spans=False),
            CeleryIntegration(
                monitor_beat_tasks=production,
                # Sentry Crons requires whole minutes. Delivery runs every five seconds.
                exclude_beat_tasks=["^deliver$", "^developer-delivery$"],
            ),
            LoggingIntegration(level=logging.WARNING, breadcrumb_level=None),
        ],
        before_send=_filter_error,
        before_send_log=_application_logs,
        max_breadcrumbs=0,
        trace_propagation_targets=[],
        data_collection={
            "user_info": False,
            "cookies": {"mode": "off"},
            "http_headers": {"request": {"mode": "off"}},
            "http_bodies": [],
            "url_query_params": {"mode": "off"},
            "stack_frame_variables": False,
            "database_query_data": False,
            "queues": False,
        },
    )
