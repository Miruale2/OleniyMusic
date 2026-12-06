#!/usr/bin/env python3
"""Do not publish an APK when native Android tests crashed or have not run."""
import argparse
import json
import os
import re
import subprocess
import time


def validation_state(jobs):
    """Return pending/success/failure, never equate zero executed jobs to green."""
    for name in ("verify", "android-integration"):
        matches = [j for j in jobs if j["name"] == name]
        if not matches or matches[-1]["status"] != "completed":
            return "pending"
        if matches[-1].get("conclusion") != "success":
            return "failure"
    return "success"


def gh(path):
    return json.loads(subprocess.check_output(["gh", "api", path], text=True))


def wait(commit, timeout=1500):
    if not re.fullmatch(r"[a-f0-9]{64}", commit):
        raise ValueError("An exact SHA-256 repository source commit is required")
    repo = os.environ.get("GH_REPO", "Miruale2/OleniyMusic")
    deadline = time.monotonic() + timeout
    while True:
        runs = gh(f"repos/{repo}/actions/runs?head_sha={commit}&per_page=100")["workflow_runs"]
        candidates = [r for r in runs if r["path"] == ".github/workflows/flutter.yml"
                      and r["head_sha"] == commit]
        if candidates:
            run = max(candidates, key=lambda r: r["id"])
            jobs = gh(f"repos/{repo}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
            state = validation_state(jobs)
            if state == "success":
                print("PASS exact-source Flutter verification and native Android CI.", flush=True)
                return
            if state == "failure" or run["status"] == "completed":
                raise RuntimeError("Native Android/Flutter CI did not pass; APK remains an Actions artifact")
        if time.monotonic() >= deadline:
            raise TimeoutError("Timed out waiting for native validation; no release was published")
        print("Waiting for exact-source native Android verification.", flush=True)
        time.sleep(min(15, max(0, deadline - time.monotonic())))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--commit", required=True)
    args = parser.parse_args()
    wait(args.commit)
