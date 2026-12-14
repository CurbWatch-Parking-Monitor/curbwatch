"""Public, runtime-only settings for the landing page and the PWA."""

import os
import re

from django.conf import settings
from django.http import HttpResponseRedirect, JsonResponse
from django.http.request import split_domain_port
from django.views.decorators.cache import never_cache
from django.views.decorators.http import require_safe


@never_cache
@require_safe
def open_app(request, *, mode):
    origin = settings.WEB_ORIGIN
    host, _ = split_domain_port(request.get_host())
    if host in {"localhost", "127.0.0.1", "[::1]"} and origin == "https://app.curbwatch.io":
        origin = f"http://localhost:{settings.WEB_PORT}"
    return HttpResponseRedirect(f"{origin}/#{mode}")


@never_cache
@require_safe
def browser_config(request, *, web=False):
    # Only accept a public client key. Never expose SENTRY_DSN or a legacy secret.
    prefix = "SENTRY_WEB" if web else "SENTRY_LANDING"
    dsn = os.getenv(f"{prefix}_DSN", "").strip()
    # The PWA's connect-src policy allows only Sentry's US ingest hosts.
    host = r"o[0-9]+\.ingest\.us\.sentry\.io" if web else r"[a-zA-Z0-9.-]+(?::\d+)?(?:/[\w.-]+)*"
    if not re.fullmatch(rf"https://[a-zA-Z0-9]+@{host}/[0-9]+", dsn):
        return JsonResponse({})
    production = os.getenv("SENTRY_ENVIRONMENT") == "production"
    config = {"dsn": dsn, "environment": "production" if production else "development"}
    release = os.getenv(f"{prefix}_RELEASE", "").strip()
    if release:
        config["release"] = release
    return JsonResponse(config)
