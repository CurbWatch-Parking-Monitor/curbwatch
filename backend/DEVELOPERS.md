# CurbWatch public API and MCP

The REST API and hosted Model Context Protocol (MCP) server share [12 operations](core/developer/operations.py), their [input and output models](core/developer/contracts.py), vehicle permissions and account limits. The [app API](API.md) stays separate. Web sign-in is required to issue or replace a key, register a webhook or approve an agent.

## Local setup

Follow the [server setup](README.md) to generate the root `.env` once. For an existing development installation, add these origins for the default ports. Preserve your existing database and application secrets.

~~~dotenv
API_ORIGIN=http://localhost:8086
MCP_ORIGIN=http://localhost:8087
WEB_ORIGIN=http://localhost:8088
~~~

Run `docker compose --profile web up --build -d --wait` at the repository root. The init service applies migration 0008 and backfills public UUIDs for existing tickets. Run the API, MCP, scheduler and workers from the same image. The API image includes the pinned Scalar browser bundle and license.

1. Open the [web profile](http://localhost:8088/#settings/developer) and sign in. In **Profile → API access**, leave **Parking activity** selected for a read-only start. For private operations, select permissions and enrolled vehicles. Confirm your password and save the key when shown.
2. Open [Scalar](http://localhost:8086/docs/) or download the [public OpenAPI file](http://localhost:8086/api/public/v1/openapi.json). Start with `GET usage/`. Scalar sends real requests and does not persist authentication. Keep the key in a secret store and send it only as `X-API-Key`.
3. Connect an OAuth-capable Streamable HTTP client to `http://localhost:8087/mcp`. Use dynamic client registration, authorization code with S256 PKCE and a matching resource URI. Approve the client and callback in the browser. Select the vehicles separately for that client. The agent never needs the key. Try `get_usage`, then `compare_activity`.
4. The [integration guide](http://localhost:8086/docs/integrations/) includes the tool table, lookup and polling examples, event verification and signature checks. Use a public HTTPS receiver that you control for webhooks. A loopback receiver is intentionally rejected.

~~~sh
curl -i -H "X-API-Key: $CURBWATCH_KEY" http://localhost:8086/api/public/v1/usage/
~~~

One account can have one active key. New enrollments require reauthorization. Replacement and revocation disconnect agents and stop linked webhooks. Password changes and resets revoke access. Signing out leaves integrations running. Replace a key to change its permissions, then authorize integrations again.

## Limits

| Free allowance | How it works |
| --- | --- |
| 1 request per second | One Redis slot per account, shared by all REST clients and MCP tools, including polling and live Scalar requests. No bursts. |
| 100 reads per UTC month | Activity, comparisons, vehicle summaries and ticket data cost one read per successful request or page. Cities, status, usage and check results have no monthly cost. |
| 5 fresh checks per UTC month | Only selected enrollments. One reservation per job. Charge on successful reconciliation. Release on failure, cancellation or unchanged publication. |
| 1 destination | Select vehicles and ticket or check events. Verification, test, retries and deliveries have no monthly cost. |

Use the same idempotency key for retries across both protocols. Requested checks and results expire after 24 hours. Wait ten minutes between new requests per vehicle. A pending check uses the original month's allowance even if it finishes after rollover. Normal app traffic and automatic monitoring are separate.

The developer plan is resolved on every request. To assign a different rate or allowance, use the Django shell as an authorized operator. Replace the example ID and limits with the intended values. Removing the override restores the free defaults without resetting usage. This sets limits only and does not bill users.

~~~python
from core.developer.models import DeveloperPlan

DeveloperPlan.objects.update_or_create(
    user_id=123,
    defaults=dict(name="Pilot", requests_per_second=2, monthly_reads=200,
                  monthly_checks=5, webhook_destinations=1),
)
~~~

## Hosting

Configure absolute HTTPS origins without paths, for example `API_ORIGIN=https://api.curbwatch.io`, `MCP_ORIGIN=https://api.curbwatch.io` and `WEB_ORIGIN=https://app.curbwatch.io`. Set `ALLOWED_HOSTS` to include the API and app hostnames, localhost and 127.0.0.1. Keep the same protected `SECRET_KEY` across services. It also protects encrypted webhook signing secrets and OAuth registration metadata.

| External path | Loopback upstream |
| --- | --- |
| API host, `/api/public/v1/`, `/docs/`, `/static/scalar/` and existing app routes | Django on `PORT` (8086) |
| MCP host, `/mcp`, `/authorize`, `/register`, `/token`, `/revoke`, `/.well-known/oauth-authorization-server`, `/.well-known/oauth-protected-resource/mcp` | Uvicorn on `MCP_PORT` (8087) |
| Web app host including `/api/v1/web/` | Web Nginx on `WEB_PORT` (8088) with same-origin cookie and CSRF checks |

Preserve the external Host header. Replace forwarding headers at the trusted proxy, including X-Real-IP for web requests. Set `MCP_TRUSTED_PROXIES` to the proxy address as seen by Uvicorn. Limit request sizes, registration and unauthenticated traffic at the edge. Disable caching for authenticated and OAuth routes. Keep request and response bodies, query strings, credentials, cookies and webhook URLs out of logs. Limit webhook worker egress to public HTTPS and the required internal services.

## Pilot controls

Set the same flags on all services. The four developer switches default to on. The existing provider switch `ENABLE_CHECKS` defaults to off and must also be enabled to run fresh checks. Review provider access, costs and disclosures before exposing new checks. For a read-only pilot, set `DEVELOPER_CHECKS=false` and `DEVELOPER_HOOKS=false`.

| Setting | Effect |
| --- | --- |
| `DEVELOPER_API` | Enables developer REST operations independently of MCP and the app. |
| `DEVELOPER_MCP` | Enables MCP and its OAuth endpoints. |
| `DEVELOPER_HOOKS` | Enables subscriptions, event creation and asynchronous delivery. |
| `DEVELOPER_CHECKS` | Accepts new on-demand checks. Previously accepted work and polling can continue when this is off. |
| `DEVELOPER_CHECK_CITIES` | Comma-separated city IDs, such as `us-ny-syracuse`. The default `*` allows all enabled providers. The [provider switches](README.md#private-ticket-checks) still apply. |
| `DEVELOPER_DAILY_CHECKS` | Global safety budget of 100 accepted on-demand jobs per UTC day by default, including attempts later refunded. This is a job count, not a monetary cap. |

Celery beat triggers lease recovery and delivery. The `checks` worker runs scheduled and requested jobs with the same vehicle lease. The `webhooks` worker handles challenges and signed events on its own queue. Verify both workers and the scheduler are running before enabling integrations. Delivery can be duplicated or out of order. Receivers should deduplicate by event ID.

Run `sh backend/test.sh` from the repository root for isolated Compose checks. The [developer tests](core/tests/test_developer.py) exercise account isolation, API and tool contracts, CSRF, OAuth, quota settlement, webhook signatures and mocked providers. Keep test accounts and traffic separate from real provider credentials.
