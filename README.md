# CurbWatch

The [native iOS app](ios/) and [self-hosted mobile backend](backend/README.md) are developed here. The app still runs independently. The [API guide](backend/API.md) covers signup, sessions, city data and private records for the upcoming integration.

## Start the backend

From a fresh checkout with Docker Compose and Python 3 installed, run the following commands.

```sh
python3 backend/bootstrap.py
docker compose up --build -d --wait
curl -fsS http://127.0.0.1:8086/health/
```

The bootstrap command creates a private .env once. The API starts with the offline Syracuse map and syncs the full public history in the background. See the [operator guide](backend/README.md) before enabling private ticket checks or exposing it outside localhost.

## Legacy self-hosted edition

The former web app and shared map remain available in [v0.4.0](https://github.com/DEADSEC-SECURITY/curbwatch/tree/v0.4.0) with its [deployment guide](https://github.com/DEADSEC-SECURITY/curbwatch/blob/v0.4.0/docs/deployment.md). Use a separate checkout, secrets and database for the mobile backend. There is no automatic migration from the old stack.

## License

CurbWatch is source-available under [PolyForm Noncommercial 1.0.0](LICENSE). See [NOTICE](NOTICE) for commercial licensing and [third-party notices](THIRD_PARTY_NOTICES.md) for components and data.
