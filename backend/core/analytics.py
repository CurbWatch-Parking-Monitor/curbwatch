"""Authenticated, first-party client observations. No general-purpose logging fields."""

import json
from datetime import UTC, datetime, timedelta
from hashlib import sha256

from django.core.cache import cache
from django.db import transaction
from django.db.models import Q
from django.utils import timezone
from drf_spectacular.utils import extend_schema
from jsonschema import Draft202012Validator
from rest_framework.exceptions import APIException, ParseError, PermissionDenied, Throttled
from rest_framework.parsers import JSONParser
from rest_framework.response import Response
from rest_framework.views import APIView

from . import web
from .analytics_catalog import client_schema
from .models import AnalyticsEvent, AnalyticsSubject

LIMIT = 32 * 1024
SCHEMA = client_schema()
EVENT = SCHEMA["$defs"]["event"]
# Dispatch directly to one closed branch, keeping the envelope and cross-field rules.
VALIDATORS = {
    branch["properties"]["event_name"]["const"]: Draft202012Validator(
        EVENT | {"$defs": SCHEMA["$defs"], "oneOf": [branch]}
    )
    for branch in EVENT["oneOf"]
}


class TooLarge(APIException):
    status_code = 413
    default_detail = "Analytics request too large."


def reject(_):
    raise ValueError


def bounded_integer(value):
    if len(value) > 6:
        raise ValueError
    return int(value)


def unique_fields(pairs):
    data = dict(pairs)
    if len(data) != len(pairs):
        raise ValueError
    return data


class StrictJSON(JSONParser):
    def parse(self, stream, media_type=None, parser_context=None):
        raw = stream.read(LIMIT + 1)
        if len(raw) > LIMIT:
            raise TooLarge
        try:
            return json.loads(
                raw.decode("utf8"),
                object_pairs_hook=unique_fields,
                parse_int=bounded_integer,
                parse_float=reject,
                parse_constant=reject,
            )
        except (ValueError, RecursionError):
            raise ParseError({"code": "invalid_json"}) from None


def validate(event, browser):
    if not isinstance(event, dict) or not isinstance(event.get("event_name"), str):
        return None
    name = event["event_name"]
    validator = VALIDATORS.get(name)
    if not validator or not validator.is_valid(event):
        return None
    ios = event["surface"] == "ios"
    data = event["event_data"]
    if ios == browser:
        return None
    if name == "session_started" and (data["browser"] == "native") != ios:
        return None
    if ios and (
        data.get("channel") == "web_push"
        or data.get("operation") == "worker_update"
        or data.get("preference") == "background_alerts"
    ):
        return None
    if browser and data.get("channel") == "ios_push":
        return None
    try:
        stamp = datetime.strptime(event["occurred_at"], "%Y-%m-%dT%H:%M:00Z").replace(tzinfo=UTC)
    except ValueError:
        return None
    if len(json.dumps(event, separators=(",", ":"))) > 2048:
        return None
    allowed = validator.schema["oneOf"][0]["properties"]["event_data"]["properties"]
    return dict(
        name=name,
        version=event["event_version"],
        surface=event["surface"],
        occurred_at=stamp,
        sequence=event["sequence"],
        data={k: data[k] for k in allowed},
    )


def key(subject, purpose, value):
    return sha256(f"{subject.pk}:{purpose}:{value}".encode()).hexdigest()


@transaction.atomic
def save(user, batch, validated, now):
    subject, _ = AnalyticsSubject.objects.select_for_update().get_or_create(user=user)
    rows = []
    ids = set()
    slots = set()
    for i, (event, fields) in enumerate(zip(batch, validated, strict=True)):
        event_key = key(subject, "event", event["event_id"])
        session_key = key(subject, "session", event["session_id"])
        slot = (session_key, fields["sequence"])
        if event_key in ids or slot in slots:
            transaction.set_rollback(True)
            return Response({"code": "event_conflict", "index": i}, status=409)
        ids.add(event_key)
        slots.add(slot)
        rows.append(dict(fields, event_key=event_key, session_key=session_key))
    matching = Q(event_key__in=ids)
    for session, seq in slots:
        matching |= Q(session_key=session, sequence=seq)
    existing = list(AnalyticsEvent.objects.filter(matching, subject=subject).values(*rows[0]))
    occupied = {(row["session_key"], row["sequence"]) for row in existing}
    known = {row["event_key"] for row in existing}
    new = []
    for i, row in enumerate(rows):
        if row in existing:
            continue
        if row["event_key"] in known or (row["session_key"], row["sequence"]) in occupied:
            transaction.set_rollback(True)
            return Response({"code": "event_conflict", "index": i}, status=409)
        earliest = max(now - timedelta(days=7), user.date_joined).replace(second=0, microsecond=0)
        if not earliest <= row["occurred_at"] <= now + timedelta(minutes=5):
            transaction.set_rollback(True)
            return Response({"code": "invalid_time", "index": i}, status=400)
        new.append(AnalyticsEvent(subject=subject, **row))
    AnalyticsEvent.objects.bulk_create(new)
    return Response({"accepted": len(new), "duplicates": len(rows) - len(new)})


class Events(APIView):
    parser_classes = [StrictJSON]
    throttle_scope = "analytics"
    browser = False

    @extend_schema(
        description="Submit one client event or an atomic batch of 1–25. See Analytics events in the staff reference for the closed JSON Schema.",
        request={"application/json": {"type": "object"}},
        responses={
            200: {
                "type": "object",
                "properties": {"accepted": {"type": "integer"}, "duplicates": {"type": "integer"}},
            }
        },
    )
    def post(self, request):
        if self.browser and request.headers.get("X-CurbWatch-Owner") != str(request.user.pk):
            raise PermissionDenied("The signed-in account is required.")
        if request.query_params or request.headers.get("Content-Encoding"):
            return Response({"code": "invalid_batch"}, status=400)
        body = request.data
        if not isinstance(body, dict):
            return Response({"code": "invalid_batch"}, status=400)
        batch = body["events"] if set(body) == {"events"} else [body]
        if not isinstance(batch, list) or not 1 <= len(batch) <= 25:
            return Response({"code": "invalid_batch"}, status=400)
        now = timezone.now()
        bucket = f"analytics:volume:{request.user.pk}:{int(now.timestamp()) // 60}"
        cache.add(bucket, 0, 120)
        if cache.incr(bucket, len(batch)) > 300:
            raise Throttled(wait=60 - now.second)
        validated = []
        for i, event in enumerate(batch):
            fields = validate(event, self.browser)
            if not fields or (i and fields["surface"] != validated[0]["surface"]):
                return Response({"code": "invalid_event", "index": i}, status=400)
            validated.append(fields)
        # A staff member trying the consumer flow does not contribute usage.
        if request.user.is_staff:
            return Response({"accepted": 0, "duplicates": 0, "excluded": len(batch)})
        return save(request.user, batch, validated, now)


class WebEvents(web.Private, Events):
    pass


def prune_events(now):
    expired = list(
        AnalyticsEvent.objects.filter(received_at__lt=now - timedelta(days=90))
        .order_by("received_at")
        .values_list("pk", "subject_id")[:5000]
    )
    if not expired:
        return
    ids, subjects = zip(*expired, strict=True)
    AnalyticsEvent.objects.filter(id__in=ids).delete()
    # Lock before rechecking so a concurrent upload cannot be deleted.
    with transaction.atomic():
        locked = list(
            AnalyticsSubject.objects.select_for_update()
            .filter(pk__in=subjects)
            .order_by("pk")
            .values_list("pk", flat=True)
        )
        AnalyticsSubject.objects.filter(pk__in=locked).exclude(
            pk__in=AnalyticsEvent.objects.values("subject_id")
        ).delete()
