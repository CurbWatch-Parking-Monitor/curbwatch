#!/bin/sh
# Run from the repo root, after generating .env. All state is disposable.
set -eu
project="curbwatch-test-$(python3 -c 'import secrets; print(secrets.token_hex(6))')"
export MAIL_ENABLED=false APNS_ENABLED=false FCM_ENABLED=false
export BREVO_SMTP_LOGIN='' BREVO_SMTP_KEY='' APNS_PRIVATE_KEY='' FCM_SERVICE_ACCOUNT_JSON=''
export WEB_PUSH_PRIVATE_KEY='' WEB_PUSH_PUBLIC_KEY=''
export SENTRY_DSN=
export SENTRY_WEB_DSN=''
export PORT=0 MCP_PORT=0 ENABLE_CHECKS=false SYNC_PUBLIC=false
export SENTRY_LANDING_DSN=''
compose() {
    docker compose -p "$project" "$@"
}
cleanup() {
    compose down -v --rmi local
}
trap cleanup EXIT
compose up --build -d --wait --wait-timeout 150
compose exec -T api python manage.py makemigrations --check --dry-run
compose exec -T api python manage.py spectacular --validate --fail-on-warn --file /tmp/schema.yaml
compose exec -T api python manage.py shell -c 'from core.models import City,Block; assert City.objects.count()==1 and Block.objects.exists()'
compose run --rm --no-deps -v "$PWD/backend/examples:/input:ro" api python manage.py import_city us-ca-example /input/us-ca-example.json
compose exec -T api python manage.py shell -c 'from core.models import City; assert City.objects.count()==2'
compose -f compose.yaml -f backend/compose.test.yaml run --rm --no-deps api python manage.py test core --noinput
