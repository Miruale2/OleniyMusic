#!/usr/bin/env python3
"""Generate local secrets once; optionally emit a Kubernetes Secret to stdout."""
import argparse
import base64
import json
import os
import secrets
import sys
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--k8s", action="store_true")
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
destination = root / ".env"
if not destination.exists():
    descriptor = os.open(destination, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(descriptor, "w") as output:
        output.write("POSTGRES_PASSWORD=" + secrets.token_urlsafe(32) + "\n")
    print("Created .env with a random PostgreSQL password (mode 600).", file=sys.stderr)
values = dict(line.strip().split("=", 1) for line in destination.read_text().splitlines()
              if line.strip() and not line.startswith("#"))
if "POSTGRES_PASSWORD" not in values:
    values["POSTGRES_PASSWORD"] = secrets.token_urlsafe(32)
    with destination.open("a") as output:
        output.write("\nPOSTGRES_PASSWORD=" + values["POSTGRES_PASSWORD"] + "\n")
    print("Added PostgreSQL password; existing MySQL settings preserved.", file=sys.stderr)
if "IMPORT_KEY" not in values:
    values["IMPORT_KEY"] = base64.urlsafe_b64encode(secrets.token_bytes(32)).decode()
    with destination.open("a") as output:
        output.write("\nIMPORT_KEY=" + values["IMPORT_KEY"] + "\n")
    print("Added encryption key for Yandex import credentials.", file=sys.stderr)
if args.k8s:
    print(json.dumps({
        "apiVersion": "v1", "kind": "Secret",
        "metadata": {"name": "music-secrets", "namespace": "oleniy-music"},
        "type": "Opaque",
        "stringData": {
            "POSTGRES_PASSWORD": values["POSTGRES_PASSWORD"],
            "IMPORT_KEY": values["IMPORT_KEY"],
            "DATABASE_URL": f'postgresql://music:{values["POSTGRES_PASSWORD"]}@postgres:5432/music?sslmode=disable',
        },
    }))
