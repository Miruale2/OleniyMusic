#!/usr/bin/env python3
"""Wait for Android publication before appending independent platform assets."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("release_metadata", ROOT / "scripts/android-release.py")
metadata = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metadata)


def validate_manifest(document, expected, commit):
    for name in ("version", "build_number", "tag"):
        if document.get(name) != expected[name]:
            raise ValueError(f"Published Android manifest has mismatched {name}")
    if document.get("source_commit") != commit:
        raise ValueError("Published Android release belongs to a different source commit")
    if document.get("application_id") != "dev.oleniy.music":
        raise ValueError("Published Android application ID does not match")


def wait(timeout=2700, interval=15):
    expected = metadata.metadata(ref="")
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    repo = os.environ.get("GH_REPO", "Miruale2/OleniyMusic")
    manifest_name = f"Oleniy-Music-{expected['version']}.json"
    deadline = time.monotonic() + timeout
    while True:
        result = subprocess.run(
            ["gh", "api", f"repos/{repo}/releases/tags/{expected['tag']}"],
            capture_output=True, text=True,
        )
        if result.returncode and "HTTP 404" not in result.stderr:
            raise RuntimeError("GitHub release lookup failed; check Actions permissions")
        if result.returncode == 0:
            release = json.loads(result.stdout)
            asset = next((a for a in release["assets"] if a["name"] == manifest_name), None)
            if not release["draft"] and asset:
                raw = subprocess.check_output(
                    ["gh", "api", f"repos/{repo}/releases/assets/{asset['id']}",
                     "-H", "Accept: application/octet-stream"], text=True,
                )
                validate_manifest(json.loads(raw), expected, commit)
                print("Verified Android publication and exact source commit.", flush=True)
                return
        if time.monotonic() >= deadline:
            raise TimeoutError("Android release was not published; build artifacts remain in Actions")
        print("Waiting for the signed Android release; no partial release will be created.", flush=True)
        time.sleep(min(interval, max(0, deadline - time.monotonic())))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--timeout", type=int, default=2700)
    args = parser.parse_args()
    if not 0 <= args.timeout <= 3600:
        parser.error("timeout must be between 0 and 3600 seconds")
    wait(args.timeout)
