"""The complete developer surface. REST and MCP dispatch through this table."""

from collections.abc import Callable
from dataclasses import dataclass

from django.conf import settings
from pydantic import BaseModel, ValidationError

from . import checks
from . import contracts as c
from . import queries as q
from .access import Problem, authenticate, perform, plan_for, throttle, usage_info


@dataclass(frozen=True)
class Operation:
    path: str
    summary: str
    input: type[c.Input]
    output: type[BaseModel]
    run: Callable
    scopes: tuple[str, ...] = ()
    cost: str = "free"
    method: str = "GET"

    @property
    def description(self):
        limits = {
            "free": "No monthly charge.",
            "read": "One monthly read per request or page.",
            "check": "Confirm the vehicle and one-check cost with the user before starting. Reuse the idempotency key on retries.",
        }
        return f"{self.summary}. {limits[self.cost]} Permissions: {', '.join(self.scopes) or 'any active grant'}."


OPS = {
    "list_cities": Operation(
        "cities/", "List supported cities and coverage", c.Input, c.Cities, q.cities
    ),
    "get_status": Operation(
        "status/", "Get recent service observations", c.Input, c.Status, q.status
    ),
    "get_usage": Operation(
        "usage/",
        "Check monthly allowances and reset time",
        c.Input,
        c.UsageInfo,
        lambda a, b, p, u: usage_info(p, u),
    ),
    "get_activity": Operation(
        "activity/",
        "Look up historical block activity",
        c.Lookup,
        c.Estimate,
        lambda a, b, *_: q.estimates(b)[0],
        ("activity:read",),
        "read",
        "POST",
    ),
    "compare_activity": Operation(
        "activity/compare/",
        "Compare up to five nearby blocks",
        c.Lookup,
        c.Comparison,
        lambda a, b, *_: {"results": q.estimates(b, True)},
        ("activity:read",),
        "read",
        "POST",
    ),
    "list_vehicles": Operation(
        "vehicles/",
        "List authorized enrollments",
        c.Page,
        c.Vehicles,
        q.vehicles,
        ("vehicles:read",),
        "read",
    ),
    "get_vehicle_summary": Operation(
        "vehicles/{id}/summary/",
        "Summarize saved balances and ticket counts",
        c.ByID,
        c.Summary,
        q.summary,
        ("vehicles:read", "tickets:read"),
        "read",
    ),
    "list_vehicle_tickets": Operation(
        "vehicles/{id}/tickets/",
        "List saved tickets for one vehicle",
        c.VehiclePage,
        c.Tickets,
        q.tickets,
        ("tickets:read",),
        "read",
    ),
    "search_tickets": Operation(
        "tickets/",
        "Search authorized ticket history",
        c.Search,
        c.Tickets,
        q.tickets,
        ("tickets:read",),
        "read",
    ),
    "get_ticket": Operation(
        "tickets/{id}/",
        "Read one ticket by its CurbWatch UUID",
        c.ByID,
        c.TicketInfo,
        q.ticket,
        ("tickets:read",),
        "read",
    ),
    "request_vehicle_check": Operation(
        "vehicles/{id}/checks/",
        "Request a fresh ticket check",
        c.Refresh,
        c.Job,
        checks.request_check,
        ("checks:run",),
        "check",
        "POST",
    ),
    "get_check": Operation(
        "checks/{id}/",
        "Retrieve a check result within 24 hours",
        c.ByID,
        c.Job,
        checks.get_check,
        ("checks:run",),
    ),
}


def authorize(raw, *, agent=False):
    if not (settings.DEVELOPER_MCP if agent else settings.DEVELOPER_API):
        raise Problem(503, "unavailable", "This interface is paused.")
    access = authenticate(raw, agent)
    plan = plan_for(access.key.user_id)
    throttle(access.key.user_id, plan)
    return access, plan


def execute(name, raw, arguments, *, agent=False):
    access, plan = authorize(raw, agent=agent)
    return dispatch(name, arguments, access, plan)


def dispatch(name, arguments, access, plan):
    if name not in OPS:
        raise Problem(404, "not_found", "Unknown operation.")
    op = OPS[name]
    try:
        args = op.input.model_validate(arguments)
    except ValidationError as exc:
        raise Problem(
            400,
            "invalid_request",
            "Check the request fields.",
            fields=[
                {"field": ".".join(map(str, e["loc"])), "error": e["type"]} for e in exc.errors()
            ],
        ) from exc
    return perform(access, op, args, plan)
