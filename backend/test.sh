#!/bin/sh
# Run from the repo root, after generating .env. All state is disposable.
set -eu
project="curbwatch-test-$(python3 -c 'import secrets; print(secrets.token_hex(6))')"
export APNS_TEAM_ID='' APNS_KEY_ID=''
export BREVO_SMTP_LOGIN='' BREVO_SMTP_KEY='' APNS_PRIVATE_KEY='' FCM_SERVICE_ACCOUNT_JSON=''
export SENTRY_DSN=
export SENTRY_WEB_DSN=''
export WEB_PUSH_PRIVATE_KEY='' WEB_PUSH_PUBLIC_KEY=''
export PORT=0 MCP_PORT=0 SENTRY_LANDING_DSN=''
export NYC_APP_TOKEN='' CAPSOLVER_API_KEY=''
compose() {
    docker compose -p "$project" "$@"
}
cleanup() {
    compose down -v --rmi local
}
trap cleanup EXIT
# Run a seeded stack without Beat so tests never start live municipal downloads.
compose up --build -d --wait --wait-timeout 300 api checks imports webhooks delivery mcp
# The API learns what is configured without receiving any provider secrets.
compose exec -T api python manage.py shell -c 'from django.conf import settings; assert not settings.DELIVERY_PROVIDERS'
(
    before=$(compose config --hash api)
    export BREVO_SMTP_LOGIN=example BREVO_SMTP_KEY=fixture APNS_TEAM_ID=example APNS_KEY_ID=example APNS_PRIVATE_KEY=fixture
    export FCM_SERVICE_ACCOUNT_JSON='{"private_key":"fixture","client_email":"test@example.invalid","project_id":"demo","token_uri":"https://example.invalid"}'
    # A normal Compose update must recreate producers when credentials appear.
    test "$before" != "$(compose config --hash api)"
    for service in api delivery; do
        compose run --rm -T --no-deps "$service" python manage.py shell <<'PY'
import os
from django.conf import settings
assert settings.DELIVERY_PROVIDERS == {"ios", "android", "mail"}
for secret in (settings.EMAIL_HOST_PASSWORD, settings.APNS_PRIVATE_KEY, settings.FCM_CREDENTIALS):
    assert bool(secret) == (os.getenv("DELIVERY_WORKER") == "true")
PY
    done
)
compose exec -T api python manage.py makemigrations --check --dry-run
compose exec -T api python manage.py spectacular --validate --fail-on-warn --file /tmp/schema.yaml
compose exec -T api python manage.py shell <<'PY'
import gzip, hashlib
from rest_framework.test import APIClient
from core.models import User
from core.models import City, PublicViolation
from core.providers.ticket_agencies import TICKET_ONLY

points = {"us-ny-syracuse": (43.042, -76.136), "us-dc-washington": (38.898, -77.026)}
nyc = "us-ny-new-york-city"
points[nyc] = (40.754, -73.986)
points["us-md-montgomery-county"] = (38.988, -77.097)
points["us-ny-buffalo"] = (42.890, -78.874)
monitoring = set(points) | TICKET_ONLY.keys()
denver = "us-co-denver"
points[denver] = (39.740, -104.990)
street_maps = {"us-co-boulder": (40.017, -105.279), "us-co-colorado-springs": (38.834, -104.823)}
street_maps.update({
    "us-md-annapolis": (38.978,-76.492), "us-md-frederick": (39.414,-77.410),
    "us-md-greenbelt": (39.001,-76.879), "us-md-hyattsville": (38.955,-76.940),
    "us-md-laurel": (39.105,-76.85), "us-md-howard-county": (39.214,-76.858),
    "us-md-prince-georges-county": (38.815,-76.75),
})
points.update(street_maps)
assert set(City.objects.values_list("code", flat=True)) == monitoring | {denver} | set(street_maps)
assert not PublicViolation.objects.exists()
client = APIClient(HTTP_HOST="127.0.0.1")
assert client.get("/maps/v1/catalog.json").status_code == 404
assert client.get("/api/v1/maps/catalog/").status_code == 401
client.force_authenticate(User(email="map-test@example.invalid",pk=1))
catalog = client.get("/api/v1/maps/catalog/").json()
assert {c["code"] for c in catalog["cities"]} == set(points)
for city in catalog["cities"]:
    digest = city["files"][0]["hash"]
    response = client.get("/api/v1/maps/files/" + digest + "/")
    assert hashlib.sha256(gzip.decompress(response.content)).hexdigest() == digest
cities = client.get("/api/v1/cities/").json()["results"]
assert {city["code"] for city in cities if city["ticket_checks"]} == monitoring, "Monitoring defaults"
for code, (lat, lon) in points.items():
    result = client.post(
        "/api/v1/streets/nearby/",
        {"latitude": lat, "longitude": lon},
        content_type="application/json",
    ).json()
    assert result["code"] == code and result["snapshot"]["streets"], code
    if code in street_maps:
        snapshot = result["snapshot"]
        assert snapshot["version"] == 4 and snapshot["timeZone"] == ("America/New_York" if code.startswith("us-md-") else "America/Denver")
        assert snapshot["weeks"] == 0 and snapshot["categories"] == []
        assert all(set(b) == {"key", "lines", "block", "from", "to"} for s in snapshot["streets"] for b in s["blocks"])
        continue
    if code == denver:
        snapshot = result["snapshot"]
        assert snapshot["version"] == 3 and snapshot["timeZone"] == "America/Denver"
        assert sum(snapshot["citywide"]["categories"].values()) > 0
        assert any(b.get("sweeping") for s in snapshot["streets"] for b in s["blocks"])
        assert all("tickets" not in b for s in snapshot["streets"] for b in s["blocks"])
        continue
    assert any(b["tickets"] for s in result["snapshot"]["streets"] for b in s["blocks"]), code
for borough, lat, lon in [
    ("Manhattan", 40.754, -73.986), ("Brooklyn", 40.687, -73.978),
    ("Bronx", 40.861, -73.891), ("Queens", 40.749, -73.883),
    ("Staten Island", 40.641, -74.077),
]:
    area = client.post("/api/v1/streets/nearby/", {"latitude":lat,"longitude":lon},content_type="application/json").json()
    assert sum(len(s["blocks"]) for s in area["snapshot"]["streets"]) <= 250
    assert area["code"] == nyc and any(s["name"].endswith(borough) and any(b["tickets"] for b in s["blocks"]) for s in area["snapshot"]["streets"]), borough
PY
compose run --rm --no-deps -v "$PWD/backend/examples:/input:ro" api python manage.py import_city us-ca-example /input/us-ca-example.json
compose exec -T api python manage.py shell -c 'from core.models import City; from core.providers import IMPORTERS, STREET_MAPS, PASSPORT, BALTIMORE; assert set(City.objects.filter(coverage_end__isnull=False).values_list("pk", flat=True)) == (IMPORTERS.keys() - {BALTIMORE}) | STREET_MAPS.keys() | PASSPORT.keys() | {"us-ca-example"}'
compose -f compose.yaml -f compose.override.yaml -f backend/compose.test.yaml run --rm --no-deps api python manage.py test core --noinput
