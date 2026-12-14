"""Public, runtime-only settings for the static site."""

import os
import re

from django.http import JsonResponse
from django.views.decorators.cache import never_cache
from django.views.decorators.http import require_safe


@never_cache
@require_safe
def browser_config(request):
    # Only accept a public client key. Never expose SENTRY_DSN or a legacy secret.
    dsn = os.getenv("SENTRY_LANDING_DSN", "").strip()
    if not re.fullmatch(r"https://[a-zA-Z0-9]+@[a-zA-Z0-9.-]+(?::\d+)?(?:/[\w.-]+)*/\d+", dsn):
        return JsonResponse({})
    production = os.getenv("SENTRY_ENVIRONMENT") == "production"
    config = {"dsn": dsn, "environment": "production" if production else "development"}
    release = os.getenv("SENTRY_LANDING_RELEASE", "").strip()
    if release:
        config["release"] = release
    return JsonResponse(config)
