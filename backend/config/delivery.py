"""Derive provider availability without copying private credentials into producers."""

from pathlib import Path

from django.core.exceptions import ImproperlyConfigured


def delivery_providers(login, smtp_key, team, key_id, signing_key, firebase):
    # Only non-sending Compose services mount the read-only credential projection.
    # The delivery worker and standalone Django derive it from the actual credentials.
    projection = Path("/delivery-providers")
    if projection.is_file():
        return frozenset(projection.read_text().split())

    providers = set()
    if login.strip() and smtp_key.strip():
        providers.add("mail")
    if team.strip() and key_id.strip() and signing_key.strip():
        providers.add("ios")
    if firebase is not None:
        fields = ("private_key", "project_id", "client_email", "token_uri")
        if not all(
            isinstance(firebase.get(field), str) and firebase[field].strip() for field in fields
        ):
            raise ImproperlyConfigured("Incomplete FCM_SERVICE_ACCOUNT_JSON.")
        providers.add("android")
    return frozenset(providers)
