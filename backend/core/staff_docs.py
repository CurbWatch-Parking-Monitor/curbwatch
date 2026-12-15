"""The admin session protects the reference, independently of app credentials."""

from copy import deepcopy

from django.conf import settings
from django.contrib import admin
from django.contrib.staticfiles.storage import staticfiles_storage
from django.http import FileResponse, JsonResponse
from django.shortcuts import render
from django.urls import path, reverse
from django.views.decorators.cache import never_cache
from django.views.decorators.http import require_safe
from drf_spectacular.generators import EndpointEnumerator, SchemaGenerator
from drf_spectacular.views import SpectacularAPIView
from rest_framework.authentication import SessionAuthentication
from rest_framework.permissions import IsAdminUser

from . import analytics_catalog, web
from .accounts import WEB_COOKIE


class BrowserRoutes(EndpointEnumerator):
    # These views opt out of the native schema. Only include real browser routes.
    def should_include_endpoint(self, path, callback):
        return path.startswith("/api/v1/web/") and issubclass(
            getattr(callback, "cls", object), web.Browser
        )


def _object(**properties):
    return {"type": "object", "properties": properties, "required": list(properties)}


def _json(schema):
    return {"content": {"application/json": {"schema": schema}}}


def _browser_only(route, method):
    string = {"type": "string"}
    number = {"type": "number"}
    subscription = _object(endpoint=string, keys=_object(auth=string, p256dh=string))
    bounds = dict(code=string, west=number, east=number, north=number, south=number)
    payloads = {
        "streets/viewport/": _object(**bounds),
        "streets/overview/": _object(
            **bounds,
            day={"type": "integer", "minimum": 0, "maximum": 6, "description": "Monday is 0."},
            start={"type": "integer", "minimum": 0, "maximum": 23},
            count={"type": "integer", "minimum": 1, "maximum": 25},
        ),
        "push/": subscription,
        "reminders/": _object(
            subscription=subscription,
            events={
                "type": "object",
                "additionalProperties": {"type": "string", "format": "date-time"},
            },
        ),
        "profile/api-key/": {
            "type": "object",
            "required": ["action"],
            "properties": {"action": {"type": "string"}},
            "description": "Key, OAuth grant or webhook action with its account-specific arguments.",
        },
    }
    replies = {
        "bootstrap/": {
            "type": "object",
            "properties": {
                "user": {"nullable": True, "allOf": [{"$ref": "#/components/schemas/Profile"}]},
                "expires_at": {"type": "string", "format": "date-time"},
                "push_key": string,
                "ticket_push": {"type": "boolean"},
            },
        },
        "streets/overview/": _object(
            unrated=string, low=string, moderate=string, high=string, weekday=string
        ),
        "streets/viewport/": {"$ref": "#/components/schemas/NearbyResult"},
    }
    op = {
        "operationId": "web_" + route.strip("/").replace("/", "_").replace("-", "_") + "_" + method
    }
    if route in payloads and method in {"put", "post"}:
        op["requestBody"] = {"required": True, **_json(payloads[route])}
    if route in {"push/", "reminders/"}:
        op["responses"] = {"204": {"description": "No content"}}
    else:
        op["responses"] = {
            "200": {"description": "Success", **_json(replies.get(route, {"type": "object"}))}
        }
    return op


def _browser_operation(route, method, callback, paths):
    original = paths.get("/api/v1/" + route, {}).get(method)
    if original:
        op = deepcopy(original)
        op["operationId"] = "web_" + original["operationId"]
    else:
        op = _browser_only(route, method)
    private = issubclass(callback.cls, web.Private)
    op.update(
        tags=["Web · " + _group(route)],
        servers=[{"url": settings.WEB_ORIGIN}],
        security=[{"browserSession": []}] if private else [],
    )
    if private:
        op.setdefault("parameters", []).append(
            {
                "in": "header",
                "name": "X-CurbWatch-Owner",
                "required": route.startswith(("friends/", "analytics/")),
                "schema": {"type": "integer"},
                "description": "Signed-in account ID for cross-tab checks.",
            }
        )
    if method != "get":
        op.setdefault("parameters", []).append(
            {
                "in": "header",
                "name": "X-CSRFToken",
                "required": True,
                "schema": {"type": "string"},
                "description": "Current csrftoken cookie value. Sign-in rotates the cookie.",
            }
        )
    if route in {"auth/login/", "auth/signup/"}:
        for code, response in op["responses"].items():
            if code.startswith("2"):
                response.update(
                    _json(
                        _object(
                            user={"$ref": "#/components/schemas/Profile"},
                            expires_at={"type": "string", "format": "date-time"},
                        )
                    )
                )
    if route == "parking/" and method == "post":
        body = op["requestBody"]["content"]["application/json"]
        body["schema"] = {"allOf": [body["schema"], _object(owner={"type": "integer"})]}
    return op


def _group(route):
    return {
        "auth": "Account",
        "bootstrap": "Account",
        "account-data": "Account",
        "cities": "Maps",
        "streets": "Maps",
        "garage-cars": "Vehicles",
        "vehicles": "Vehicles",
        "profile": "Developer settings",
        "devices": "Notifications",
        "push": "Notifications",
        "reminders": "Notifications",
    }.get(route.split("/")[0], route.split("/")[0].capitalize())


def app_schema():
    # Build from serializers and route metadata only, never a staff member's data.
    spec = SchemaGenerator().get_schema(request=None, public=True)
    spec["info"].update(
        title="CurbWatch • Private API",
        description=(
            "Staff reference for the native and web apps. Use a bearer session for private "
            "native operations. Web requests use the app origin, a browser session cookie "
            "and a CSRF token for writes. Start with GET /api/v1/web/bootstrap/. "
            "Admin sign-in only unlocks these docs. Run requests in the corresponding app environment."
        ),
    )
    spec["servers"] = [{"url": settings.API_ORIGIN}]
    spec["components"]["securitySchemes"]["browserSession"] = {
        "type": "apiKey",
        "in": "cookie",
        "name": WEB_COOKIE,
    }
    paths = {p: ops for p, ops in spec["paths"].items() if p.startswith("/api/v1/")}
    for url, operations in paths.items():
        for op in operations.values():
            op["tags"] = ["Native · " + _group(url.removeprefix("/api/v1/"))]
    for url, _, verb, callback in BrowserRoutes().get_api_endpoints():
        url = url.replace("{pk}", "{id}")
        method = verb.lower()
        route = url.removeprefix("/api/v1/web/")
        paths.setdefault(url, {})[method] = _browser_operation(route, method, callback, paths)
    spec["paths"] = paths
    spec["x-curbwatch-analytics"] = analytics_catalog.catalog()
    spec["info"]["description"] += (
        f"\n\n[Analytics events]({reverse('staff-analytics')}) lists the supported client "
        "payloads and the outcomes Django can derive."
    )
    return spec


@require_safe
def reference(request, *, analytics=False):
    response = render(request, "developer/private_reference.html", {"analytics": analytics})
    response["Referrer-Policy"] = "no-referrer"
    response["Content-Security-Policy"] = (
        "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; "
        "connect-src 'self'; img-src 'self' data: blob:; font-src 'self' data:; "
        "worker-src 'self' blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
    )
    return response


@require_safe
def bundle(request):
    # Both admin gateways admit only /admin/ and /static/admin/. Reuse the
    # pinned local build without opening any other static or proxy path.
    return FileResponse(
        staticfiles_storage.open("scalar/standalone.js"), content_type="application/javascript"
    )


@never_cache
@require_safe
def schema(request, *, analytics=False):
    if not admin.site.has_permission(request):
        return JsonResponse({"detail": "Staff sign-in required."}, status=403)
    if analytics:
        return JsonResponse(analytics_catalog.reference())
    return JsonResponse(app_schema())


@never_cache
@require_safe
def analytics_schema(request):
    if not admin.site.has_permission(request):
        return JsonResponse({"detail": "Staff sign-in required."}, status=403)
    return JsonResponse(analytics_catalog.client_schema(), content_type="application/schema+json")


# Preserve native clients' JSON/YAML content negotiation on single-host installs.
native_schema = never_cache(
    SpectacularAPIView.as_view(
        authentication_classes=[SessionAuthentication], permission_classes=[IsAdminUser]
    )
)

urlpatterns = [
    path("", admin.site.admin_view(reference), name="staff-api-docs"),
    path("scalar.js", admin.site.admin_view(bundle), name="staff-scalar"),
    path("openapi.json", schema, name="staff-openapi"),
    path(
        "analytics/", admin.site.admin_view(reference), {"analytics": True}, name="staff-analytics"
    ),
    path("analytics/openapi.json", schema, {"analytics": True}, name="staff-analytics-openapi"),
    path("analytics-events-v1.schema.json", analytics_schema, name="staff-analytics-schema"),
]
