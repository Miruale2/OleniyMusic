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
        output.write("MYSQL_ROOT_PASSWORD=" + secrets.token_urlsafe(32) + "\n")
        output.write("MYSQL_PASSWORD=" + secrets.token_urlsafe(32) + "\n")
    print("Created .env with random passwords (mode 600).", file=sys.stderr)
values = dict(line.strip().split("=", 1) for line in destination.read_text().splitlines()
              if line.strip() and not line.startswith("#"))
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
            "MYSQL_ROOT_PASSWORD": values["MYSQL_ROOT_PASSWORD"],
            "MYSQL_PASSWORD": values["MYSQL_PASSWORD"],
            "IMPORT_KEY": values["IMPORT_KEY"],
            "DATABASE_URL": f'mysql+pymysql://music:{values["MYSQL_PASSWORD"]}@mysql:3306/music?charset=utf8mb4',
        },
    }))
