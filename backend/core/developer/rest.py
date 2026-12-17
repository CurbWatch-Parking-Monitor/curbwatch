import json

from django.conf import settings
from django.http import HttpResponseNotAllowed, JsonResponse
from django.urls import path
from django.views.decorators.csrf import csrf_exempt
from django.views.decorators.http import require_safe

from .access import Problem
from .hooks import EVENTS
from .operations import OPS, authorize, dispatch

BASE = "/api/public/v1/"


@csrf_exempt
def endpoint(request, name, **params):
    op = OPS[name]
    if request.method != op.method:
        return HttpResponseNotAllowed([op.method])
    try:
        if request.headers.get("Authorization"):
            raise Problem(401, "unauthorized", "Send only X-API-Key.")
        access, plan = authorize(request.headers.get("X-API-Key"))
        data = request.GET.dict()
        if op.method == "POST":
            if request.GET or (request.body and request.content_type != "application/json"):
                raise Problem(400, "invalid_request", "Send JSON in the request body.")
            try:
                data = json.loads(request.body or b"{}")
            except (ValueError, RecursionError) as exc:
                raise Problem(400, "invalid_json", "Send a JSON object.") from exc
        if not isinstance(data, dict) or params.keys() & data.keys() or "idempotency_key" in data:
            raise Problem(400, "invalid_request", "Use the documented path and headers.")
        if op.cost == "check":
            data["idempotency_key"] = request.headers.get("Idempotency-Key", "")
        result, usage = dispatch(name, {**data, **params}, access, plan)
    except Problem as exc:
        response = JsonResponse(exc.data, status=exc.status)
        if "retry_after" in exc.data:
            response["Retry-After"] = str(exc.data["retry_after"])
        return response
    response = JsonResponse(result, status=202 if op.cost == "check" else 200)
    if op.cost == "check":
        response["Location"] = f"{BASE}checks/{result['id']}/"
        response["Retry-After"] = str(result["poll_after_seconds"])
    for bucket in ("reads", "checks"):
        for field in ("limit", "remaining"):
            response[f"X-{bucket.title()}-{field.title()}"] = str(usage[bucket][field])
    response["X-Quota-Reset"] = usage["reset_at"]
    return response


def schema():
    schemas = {}
    paths = {}

    def model(cls):
        spec = cls.model_json_schema(ref_template="#/components/schemas/{model}")
        schemas.update(spec.pop("$defs", {}))
        schemas[cls.__name__] = spec
        return {"$ref": "#/components/schemas/" + cls.__name__}

    for name, op in OPS.items():
        result = {
            "description": op.summary,
            "content": {"application/json": {"schema": model(op.output)}},
            "headers": {
                **{
                    f"X-{bucket}-{field}": {"schema": {"type": "integer"}}
                    for bucket in ("Reads", "Checks")
                    for field in ("Limit", "Remaining")
                },
                "X-Quota-Reset": {"schema": {"type": "string", "format": "date-time"}},
            },
        }
        if op.cost == "check":
            result["headers"].update(
                {
                    "Location": {
                        "schema": {"type": "string"},
                        "description": "Poll this path until finished.",
                    },
                    "Retry-After": {
                        "schema": {"type": "integer"},
                        "description": "Wait this many seconds before polling.",
                    },
                }
            )
        responses = {"202" if op.cost == "check" else "200": result}
        for code, detail in {
            "400": "Invalid request",
            "401": "Invalid key",
            "403": "Missing permission",
            "404": "No record or coverage",
            "409": "Conflict or scheduled check in progress",
            "429": "rate_limit_exceeded, vehicle_cooldown or monthly_quota_exceeded (reads or checks). Respect Retry-After.",
            "503": "Temporarily unavailable",
        }.items():
            responses[code] = {
                "description": detail,
                "content": {
                    "application/json": {
                        "schema": {
                            "type": "object",
                            "properties": {
                                "code": {"type": "string"},
                                "detail": {"type": "string"},
                                "retry_after": {"type": "integer"},
                                "bucket": {"type": "string"},
                                "reset_at": {"type": "string", "format": "date-time"},
                            },
                        }
                    }
                },
            }
        responses["429"]["headers"] = {"Retry-After": {"schema": {"type": "integer"}}}
        operation = {
            "operationId": name,
            "summary": op.summary,
            "description": op.description,
            "tags": [op.path.split("/")[0].title()],
            "responses": responses,
        }
        if op.path.startswith("activity"):
            operation["requestBody"] = {
                "required": True,
                "content": {
                    "application/json": {
                        "schema": model(op.input),
                        "example": {
                            "latitude": 43.0416,
                            "longitude": -76.13555,
                            "start": "2026-12-15T10:00:00-05:00",
                            "hours": 4,
                        },
                    }
                },
            }
        else:
            spec = op.input.model_json_schema()
            operation["parameters"] = [
                {
                    "name": "Idempotency-Key" if k == "idempotency_key" else k,
                    "in": {"id": "path", "idempotency_key": "header"}.get(k, "query"),
                    "required": k in spec.get("required", []),
                    "schema": v,
                }
                for k, v in spec["properties"].items()
            ]
        paths[BASE + op.path] = {op.method.lower(): operation}
    webhooks = {
        event: {
            "post": {
                "requestBody": {
                    "required": True,
                    "content": {
                        "application/json": {
                            "schema": {
                                "type": "object",
                                "required": [
                                    "version",
                                    "id",
                                    "time",
                                    "type",
                                    "vehicle_id",
                                    "ticket_id" if event.startswith("ticket.") else "check_id",
                                ],
                                "properties": {
                                    "version": {"const": 1},
                                    "id": {"type": "string", "format": "uuid"},
                                    "time": {"type": "string", "format": "date-time"},
                                    "type": {"const": event},
                                    "vehicle_id": {"type": "string", "format": "uuid"},
                                    **(
                                        {"outcome": {"enum": ["succeeded", "unchanged"]}}
                                        if event == "vehicle.check_completed"
                                        else {
                                            "outcome": {"const": "failed"},
                                            "reason": {"type": "string"},
                                        }
                                        if event == "vehicle.check_failed"
                                        else {}
                                    ),
                                    ("ticket_id" if event.startswith("ticket.") else "check_id"): {
                                        "type": "string",
                                        "format": "uuid",
                                    },
                                },
                            }
                        }
                    },
                },
                "security": [],
                "responses": {"200": {"description": "Event received"}},
            }
        }
        for event in EVENTS
    }
    return {
        "openapi": "3.1.0",
        "servers": [{"url": settings.API_ORIGIN}],
        "info": {
            "title": "CurbWatch developer API",
            "version": "1.0.0",
            "description": (
                f"Create a key on the web in [Settings → API & MCP]({settings.WEB_ORIGIN}/#settings/developer). Try GET usage first. "
                "Free accounts share 100 reads and five fresh checks per UTC month across REST and MCP. "
                "Allow one second between calls, including free operations. A monthly limit resets on the first. "
                "Activity reports historical ticket frequency, never permission to park. "
                f"Connect an agent to `{settings.MCP_ORIGIN}/mcp` with browser authorization. [Integration guide](/docs/integrations/)."
            ),
        },
        "security": [{"developerKey": []}],
        "components": {
            "securitySchemes": {
                "developerKey": {"type": "apiKey", "in": "header", "name": "X-API-Key"}
            },
            "schemas": schemas,
        },
        "paths": paths,
        "webhooks": webhooks,
    }


@require_safe
def openapi(request):
    try:
        if request.headers.get("Authorization"):
            raise Problem(401, "unauthorized", "Send only X-API-Key.")
        authorize(request.headers.get("X-API-Key"))
    except Problem as exc:
        return JsonResponse(exc.data, status=exc.status)
    return JsonResponse(schema())


urlpatterns = [path("openapi.json", openapi)] + [
    path(op.path.replace("{id}", "<uuid:id>"), endpoint, {"name": name}) for name, op in OPS.items()
]
