#!/usr/bin/env python3
"""Audit the FINAL Android APK, not debug resources or the source res folder.

Usage: python3 scripts/verify-media-apk.py app-release.apk --aapt2 /sdk/build-tools/36.0.0/aapt2
Exits nonzero if shrinking removed a notification/MediaSession action icon.
"""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile

REQUIRED_ICONS = (
    "ic_stat_music",
    "audio_service_play_arrow",
    "audio_service_pause",
    "audio_service_stop",
    "audio_service_skip_next",
    "audio_service_skip_previous",
    "audio_service_fast_forward",
    "audio_service_fast_rewind",
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("--aapt2", type=Path)
    args = parser.parse_args()
    aapt2 = args.aapt2 or shutil.which("aapt2")
    if not aapt2:
        sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
        if sdk:
            candidates = list((Path(sdk) / "build-tools").glob("*/aapt2"))
            if candidates:
                aapt2 = max(
                    candidates,
                    key=lambda p: tuple(int(n) for n in re.findall(r"\d+", p.parent.name)),
                )
    if not aapt2:
        parser.error("Specify --aapt2 or ANDROID_HOME with installed build-tools")
    with zipfile.ZipFile(args.apk) as archive:
        bad = archive.testzip()
        if bad:
            sys.exit(f"FAIL: corrupted APK entry: {bad}")
        if "resources.arsc" not in archive.namelist():
            sys.exit("FAIL: APK has no resource table")
    dump = subprocess.run(
        [str(aapt2), "dump", "resources", str(args.apk)],
        check=True, text=True, capture_output=True,
    ).stdout
    resources = {
        name: int(resource_id, 16)
        for resource_id, name in re.findall(
            r"resource\s+(0x[0-9a-fA-F]+)\s+drawable/([A-Za-z0-9_]+)", dump,
        )
    }
    missing = [name for name in REQUIRED_ICONS if not resources.get(name)]
    if missing:
        sys.exit("FAIL: media icons removed from APK: " + ", ".join(missing))
    for name in REQUIRED_ICONS:
        print(f"OK drawable/{name}: 0x{resources[name]:08x}")
    print(f"PASS: {len(REQUIRED_ICONS)} media icons retained in {args.apk.name}")


if __name__ == "__main__":
    main()
