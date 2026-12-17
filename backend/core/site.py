"""Public website views and runtime settings for the landing page and the PWA."""

import os
import re
from functools import cache
from html.parser import HTMLParser

from django.conf import settings
from django.http import HttpResponseNotFound, HttpResponseRedirect, JsonResponse
from django.http.request import split_domain_port
from django.views import defaults
from django.views.decorators.cache import never_cache
from django.views.decorators.http import require_safe


class _LegalText(HTMLParser):
    """Read the published policy copy without navigation, scripts or link targets."""

    def __init__(self):
        super().__init__()
        self.blocks = []
        self.in_main = False
        self.block = None

    def handle_starttag(self, tag, attrs):
        if tag == "main":
            self.in_main = True
        elif self.in_main and tag in {"h2", "p", "li"}:
            self.block = tag
            self.parts = []

    def handle_data(self, data):
        if self.block:
            self.parts.append(data)

    def handle_endtag(self, tag):
        if tag == "main":
            self.in_main = False
        elif tag == self.block:
            self.blocks.append({"kind": tag, "text": "".join(self.parts).strip()})
            self.block = None


@cache
def _legal_blocks(page):
    parser = _LegalText()
    parser.feed((settings.WHITENOISE_ROOT / page / "index.html").read_text(encoding="utf-8"))
    parser.close()
    return parser.blocks


@require_safe
def legal_documents(request):
    return JsonResponse({page: _legal_blocks(page) for page in ("privacy", "terms")})


@cache
def _not_found_html():
    # The web build ships the same static document as the landing site.
    return (settings.WHITENOISE_ROOT / "404.html").read_bytes()


def page_not_found(request, exception):
    if not request.accepts("text/html") or request.path_info.startswith(
        ("/api/", "/admin/", "/static/")
    ):
        return defaults.page_not_found(request, exception)
    return HttpResponseNotFound(_not_found_html())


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
