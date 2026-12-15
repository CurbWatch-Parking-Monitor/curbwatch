"""Extend confirmed registrations when a ticket provider becomes available."""

import re
from itertools import groupby
from operator import attrgetter

from django.conf import settings
from django.db import transaction

from .models import City, User, Vehicle
from .providers import (
    buffalo,
    enabled_checkers,
    montgomery,
    montgomery_portal,
    new_york_city,
    nyc_finance,
)
from .providers.ticket_agencies import TICKET_ONLY


def garage_checkers():
    # Baltimore and Passport issuers require separate, per-agency confirmation.
    return enabled_checkers().keys() - TICKET_ONLY.keys() if settings.ENABLE_CHECKS else set()


def monitoring_cities():
    return list(
        City.objects.filter(pk__in=garage_checkers()).order_by("pk").values_list("pk", flat=True)
    )


def registration_error(code, plate, state, license_type):
    if code == new_york_city.CODE:
        if license_type not in nyc_finance.LICENSE_TYPES:
            return {"license_type": "Select a license type."}
    elif license_type:
        return {"license_type": "This city doesn’t use a license type."}

    if code in (new_york_city.CODE, buffalo.CODE):
        valid = state in nyc_finance.STATES and nyc_finance.valid_plate(plate)
    elif code == montgomery.CODE or code in TICKET_ONLY:
        valid = state in montgomery_portal.STATES and montgomery_portal.valid_plate(plate)
    else:
        valid = re.fullmatch("[A-Z0-9]{1,10}", plate) and re.fullmatch("[A-Z]{2}", state)
    if not valid:
        return {"plate": "Check the registration state and plate."}


def known_cities(monitors):
    seen = {v.city_id for v in monitors}
    for v in monitors:
        seen.update(v.considered_cities)
    return seen


def enrollment_history(rows, *, city=None, cities=None, license_type=""):
    """Carry prior stops forward when adding a city to a registration under the account lock."""
    monitors = list(rows.only("city_id", "considered_cities", "pending_nyc_type"))
    seen = known_cities(monitors)
    if cities is None:
        # A single-city enrollment leaves other *current* destinations alone. Adding
        # a second subscription must not swallow expansions awaiting dispatch.
        cities = [city] if monitors else monitoring_cities()
    considered = sorted(seen.union(cities))
    pending = ""
    if new_york_city.CODE not in considered:
        pending = license_type or next(
            (v.pending_nyc_type for v in monitors if v.pending_nyc_type), ""
        )
    history = dict(considered_cities=considered, pending_nyc_type=pending)
    if any(v.considered_cities != considered or v.pending_nyc_type != pending for v in monitors):
        rows.update(**history)
    return history


@transaction.atomic
def extend_monitoring(cities, now):
    """Process a bounded batch of owners. The next dispatch picks up any remaining work."""
    if not cities:
        return
    pending = Vehicle.objects.exclude(city_id__in=TICKET_ONLY).exclude(
        considered_cities__contains=cities
    )
    # Take the same account locks as enrollment, removal and staff corrections.
    # Re-read all siblings after locking, including multiple NYC license types.
    owners = list(
        User.objects.filter(is_active=True, pk__in=pending.values("user_id"))
        .select_for_update(no_key=True, skip_locked=True)
        .order_by("pk")
        .values_list("pk", flat=True)[:100]
    )
    if not owners:
        return
    rows = Vehicle.objects.filter(user_id__in=owners).order_by(
        "user_id", "plate", "state", "confirmed_at"
    )
    additions = []
    updated = []
    for (user_id, plate, state), group in groupby(rows, attrgetter("user_id", "plate", "state")):
        monitors = list(group)
        # A separate agency subscription alone never authorizes other checks.
        sources = [v for v in monitors if v.city_id not in TICKET_ONLY]
        if not sources:
            continue
        seen = known_cities(monitors)
        pending_type = next((v.pending_nyc_type for v in monitors if v.pending_nyc_type), "")
        considered = sorted(seen.union(cities))
        remaining_type = pending_type if new_york_city.CODE not in considered else ""
        for code in sorted(set(cities) - seen):
            kind = pending_type if code == new_york_city.CODE else ""
            if registration_error(code, plate, state, kind):
                continue
            additions.append(
                Vehicle(
                    user_id=user_id,
                    plate=plate,
                    state=state,
                    city_id=code,
                    license_type=kind,
                    notifications_enabled=all(v.notifications_enabled for v in monitors),
                    confirmed_at=sources[0].confirmed_at,
                    next_check=now,
                    considered_cities=considered,
                    pending_nyc_type=remaining_type,
                )
            )
        for v in monitors:
            if v.considered_cities != considered or v.pending_nyc_type != remaining_type:
                v.considered_cities = considered
                v.pending_nyc_type = remaining_type
                updated.append(v)
    Vehicle.objects.bulk_create(additions, batch_size=500, ignore_conflicts=True)
    Vehicle.objects.bulk_update(updated, ["considered_cities", "pending_nyc_type"], batch_size=500)
