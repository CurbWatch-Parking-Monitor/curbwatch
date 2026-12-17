#!/usr/bin/env bash
# Exercise the same two files a new server obtains from the API image.
set -euo pipefail
export CURBWATCH_VERSION=${1:?Pass the locally built release tag}
export PORT=0 MCP_PORT=0 WEB_PORT=0
api="ghcr.io/curbwatch-parking-monitor/curbwatch-api:$CURBWATCH_VERSION"
tmp=$(mktemp -d)
cd "$tmp"
project="curbwatch-release-$(python3 -c 'import secrets; print(secrets.token_hex(6))')"
compose() {
  docker compose -p "$project" -f compose.yaml "$@"
}
cleanup() {
  if [[ -e .env ]]; then
    compose down -v
  fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
mkdir backend
docker run --rm --pull=never "$api" cat /compose.yaml > compose.yaml
docker run --rm --pull=never "$api" cat bootstrap.py > backend/bootstrap.py
python3 backend/bootstrap.py
compose pull --policy missing broker redis
compose up --no-build --pull never -d --wait --wait-timeout 300 api web mcp checks imports delivery webhooks
compose exec -T api python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health/')"
curl -fsS "http://$(compose port web 8080)/index.html" -o /dev/null
compose exec -T api python manage.py migrate --check
