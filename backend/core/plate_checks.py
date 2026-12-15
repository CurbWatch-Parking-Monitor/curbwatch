"""Coordinate checks by the inputs sent to each city's ticket provider."""

import uuid
from contextlib import contextmanager
from dataclasses import dataclass

from django.db import connection, transaction
from django.utils.crypto import salted_hmac

from .developer.checks import LEASE
from .models import Vehicle
from .providers import new_york_city

SYRACUSE = "us-ny-syracuse"


@dataclass(frozen=True)
class PlateLookup:
    city: str
    plate: str
    state: str = ""
    license_type: str = ""

    @classmethod
    def for_vehicle(cls, vehicle):
        # Enrollment already canonicalizes plate text, state and registration type.
        city = vehicle.city_id
        return cls(
            city,
            vehicle.plate,
            "" if city == SYRACUSE else vehicle.state,
            vehicle.license_type if city == new_york_city.CODE else "",
        )

    def matching(self, vehicles):
        vehicles = vehicles.filter(city_id=self.city, plate=self.plate)
        if self.city != SYRACUSE:
            vehicles = vehicles.filter(state=self.state)
        if self.city == new_york_city.CODE:
            vehicles = vehicles.filter(license_type=self.license_type)
        return vehicles

    @property
    def lock_id(self):
        key = "|".join((self.city, self.plate, self.state, self.license_type))
        digest = salted_hmac("provider-lookup", key).digest()
        return int.from_bytes(digest[:8], "big", signed=True)

    @contextmanager
    def lock(self, *, wait=True):
        # A session lock spans network I/O without holding a transaction or row locks.
        # A second worker rechecks its lease after the first one releases this lock.
        with connection.cursor() as cursor:
            if wait:
                cursor.execute("SELECT pg_advisory_lock(%s)", [self.lock_id])
            else:
                cursor.execute("SELECT pg_try_advisory_lock(%s)", [self.lock_id])
                if not cursor.fetchone()[0]:
                    yield False
                    return
        try:
            yield True
        finally:
            with connection.cursor() as cursor:
                cursor.execute("SELECT pg_advisory_unlock(%s)", [self.lock_id])


@transaction.atomic
def claim_due(vehicles, now):
    """Claim all due subscriptions for a lookup together, even across the batch cutoff."""
    candidates = vehicles.only("city_id", "plate", "state", "license_type").order_by(
        "next_check", "pk"
    )
    claims = []
    seen = set()
    for candidate in candidates.iterator(chunk_size=20):
        lookup = PlateLookup.for_vehicle(candidate)
        if lookup in seen:
            continue
        seen.add(lookup)
        with connection.cursor() as cursor:
            cursor.execute("SELECT pg_try_advisory_xact_lock(%s)", [lookup.lock_id])
            if not cursor.fetchone()[0]:
                continue
        ids = list(
            lookup.matching(vehicles)
            .select_for_update(of=("self",), skip_locked=True)
            .order_by("pk")
            .values_list("pk", flat=True)
        )
        if not ids:
            continue
        lease = uuid.uuid4()
        Vehicle.objects.filter(pk__in=ids).update(lease=lease, next_check=now + LEASE)
        claims.append((ids[0], lease))
        if len(claims) == 20:
            break
    return claims
