#!/bin/sh
# Run from the repo root, after generating .env. All state is disposable.
set -eu
project="curbwatch-test-$(python3 -c 'import secrets; print(secrets.token_hex(6))')"
export MAIL_ENABLED=false APNS_ENABLED=false FCM_ENABLED=false
export BREVO_SMTP_LOGIN='' BREVO_SMTP_KEY='' APNS_PRIVATE_KEY='' FCM_SERVICE_ACCOUNT_JSON=''
export SENTRY_DSN=
export SENTRY_WEB_DSN=''
export WEB_PUSH_PRIVATE_KEY='' WEB_PUSH_PUBLIC_KEY=''
export PORT=0 MCP_PORT=0 SYNC_PUBLIC=false SENTRY_LANDING_DSN=''
# Exercise Compose defaults without inheriting local overrides. The isolated
# database has no enrolled vehicles and provider tests use synthetic responses.
export ENABLE_CHECKS='' ENABLE_NYC_CHECKS='' ENABLE_DC_CHECKS='' ENABLE_MONTGOMERY_CHECKS=''
export ENABLE_BALTIMORE_CHECKS='' PASSPORT_ENABLED_CITIES=''
export NYC_APP_TOKEN='' CAPSOLVER_API_KEY=''
compose() {
    docker compose -p "$project" "$@"
}
cleanup() {
    compose down -v --rmi local
}
trap cleanup EXIT
compose up --build -d --wait --wait-timeout 300
compose exec -T api python manage.py makemigrations --check --dry-run
compose exec -T api python manage.py spectacular --validate --fail-on-warn --file /tmp/schema.yaml
compose exec -T api python manage.py shell <<'PY'
import hashlib, json, urllib.request, zlib
from django.test import Client
from core.models import City, PublicViolation

points = {"us-ny-syracuse": (43.042, -76.136), "us-dc-washington": (38.898, -77.026)}
nyc = "us-ny-new-york-city"
points[nyc] = (40.754, -73.986)
points["us-md-montgomery-county"] = (38.988, -77.097)
points["us-ny-buffalo"] = (42.890, -78.874)
monitoring = set(points) | {"us-md-baltimore-city"}
denver = "us-co-denver"
points[denver] = (39.740, -104.990)
street_maps = {"us-co-boulder": (40.017, -105.279), "us-co-colorado-springs": (38.834, -104.823)}
points.update(street_maps)
assert set(City.objects.values_list("code", flat=True)) == monitoring | {denver} | set(street_maps)
assert not PublicViolation.objects.exists()
client = Client(HTTP_HOST="127.0.0.1")
host = "http://127.0.0.1:8000/maps/v1/"
with urllib.request.urlopen(host + "catalog.json", timeout=5) as response:
    catalog = json.load(response)
assert catalog["files"]
for digest in catalog["files"]:
    with urllib.request.urlopen(host + digest + ".cwmap", timeout=5) as response:
        assert hashlib.sha256(zlib.decompress(response.read(), -15)).hexdigest() == digest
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
        assert snapshot["version"] == 4 and snapshot["timeZone"] == "America/Denver"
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
compose exec -T api python manage.py shell -c 'from core.models import City; from core.providers import IMPORTERS; assert City.objects.filter(coverage_end__isnull=False).count()==len(IMPORTERS)+3'
compose -f compose.yaml -f compose.override.yaml -f backend/compose.test.yaml run --rm --no-deps api python manage.py test core --noinput
