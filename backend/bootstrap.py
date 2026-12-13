"""Create a fresh local Compose configuration without overwriting existing keys."""

import os
from pathlib import Path
from secrets import token_hex

path = Path(__file__).resolve().parents[1] / ".env"
with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as env:
    for key in ["SECRET_KEY", "POSTGRES_PASSWORD", "DB_PASSWORD", "BROKER_PASSWORD"]:
        print(f"{key}={token_hex(40)}", file=env)
    print(
        "ALLOWED_HOSTS=localhost,127.0.0.1\nPORT=8086\nSYNC_PUBLIC=false\nENABLE_CHECKS=false",
        file=env,
    )
