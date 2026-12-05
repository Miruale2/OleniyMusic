#!/usr/bin/env python3
"""Check the final release APK for dynamically resolved audio_service icons."""
import argparse
from pathlib import Path
import re
import subprocess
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
    parser.add_argument("--aapt2", type=Path, required=True)
    args = parser.parse_args()
    with zipfile.ZipFile(args.apk) as archive:
        bad = archive.testzip()
        if bad:
            parser.exit(1, f"FAIL: corrupted APK entry: {bad}\n")
        if "resources.arsc" not in archive.namelist():
            parser.exit(1, "FAIL: APK has no resource table\n")
    dump = subprocess.run(
        [str(args.aapt2), "dump", "resources", str(args.apk)],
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
        parser.exit(1, "FAIL: missing media icons: " + ", ".join(missing) + "\n")
    for name in REQUIRED_ICONS:
        print(f"OK drawable/{name}: 0x{resources[name]:08x}")
    print(f"PASS: {len(REQUIRED_ICONS)} media icons retained in {args.apk.name}")


if __name__ == "__main__":
    main()
