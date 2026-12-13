#!/usr/bin/env python3
"""Validate release metadata and package an audited, signed Android APK."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def metadata(root=ROOT, ref=None):
    text = (root / "flutter/pubspec.yaml").read_text()
    match = re.search(r"^version:\s*(\d+\.\d+\.\d+)\+([1-9]\d*)\s*$", text, re.M)
    if not match:
        raise ValueError("pubspec version must be X.Y.Z+positiveVersionCode")
    version, code = match.groups()
    if int(code) > 2100000000:
        raise ValueError("versionCode exceeds Android's maximum")
    # Sources without the in-app updater are still releasable (older revisions).
    # pubspec remains canonical; validate the duplicate version only if present.
    updates_path = root / "flutter/lib/services/app_updates.dart"
    if updates_path.is_file():
        updates = updates_path.read_text()
        if not re.search(rf"currentVersion\s*=\s*'{re.escape(version)}'\s*;", updates):
            raise ValueError("AppUpdates.currentVersion must match pubspec.yaml")
        updater_build = re.search(r"currentBuild\s*=\s*(\d+)\s*;", updates)
        if updater_build and int(updater_build.group(1)) != int(code):
            raise ValueError("AppUpdates.currentBuild must match pubspec.yaml versionCode")
    tag = f"android-v{version}"
    ref = os.environ.get("GITHUB_REF", "") if ref is None else ref
    if ref.startswith("refs/tags/") and ref != f"refs/tags/{tag}":
        raise ValueError(f"Tag must be {tag} for this source version")
    return {"version": version, "build_number": int(code), "tag": tag}


def find_tool(name):
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    version = os.environ.get("ANDROID_BUILD_TOOLS_VERSION")
    if version:
        if not sdk or not re.fullmatch(r"\d+\.\d+\.\d+(?:-[\w.]+)?", version):
            raise ValueError("A pinned build-tools version requires a valid ANDROID_HOME/version")
        pinned = Path(sdk) / "build-tools" / version / name
        if not pinned.is_file():
            raise ValueError(f"Pinned Android tool not installed: {pinned}")
        return str(pinned)
    candidates = list((Path(sdk) / "build-tools").glob(f"*/{name}")) if sdk else []
    if candidates:
        return str(max(candidates, key=lambda p: tuple(
            int(n) for n in re.findall(r"\d+", p.parent.name)
        )))
    tool = shutil.which(name)
    if not tool:
        raise ValueError(f"{name} not found; set ANDROID_HOME with build-tools installed")
    return tool


def check_previous(current, previous):
    if not re.fullmatch(r"\d+\.\d+\.\d+", previous.get("version", "")):
        raise ValueError("Previous release manifest has an invalid version")
    if tuple(map(int, current["version"].split("."))) <= tuple(
        map(int, previous["version"].split("."))
    ):
        raise ValueError("New release version must be newer than the published release")
    if current["build_number"] <= int(previous["build_number"]):
        raise ValueError("New Android versionCode must exceed the published versionCode")


def read_apk_identity(apk, aapt2):
    output = subprocess.check_output([aapt2, "dump", "badging", str(apk)], text=True)
    match = re.search(
        r"package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", output
    )
    if not match:
        raise ValueError("Cannot read APK application ID/version")
    return match.group(1), int(match.group(2)), match.group(3)


def verify_signer(apk, apksigner, expected):
    expected = expected.replace(":", "").strip().lower()
    if not re.fullmatch(r"[a-f0-9]{64}", expected):
        raise ValueError("Expected signing certificate must be a SHA-256 fingerprint")
    output = subprocess.check_output(
        [apksigner, "verify", "--verbose", "--print-certs", str(apk)], text=True
    )
    signers = re.findall(r"Signer #\d+ certificate SHA-256 digest: ([a-fA-F0-9]+)", output)
    if len(signers) != 1 or signers[0].lower() != expected:
        # Certificate fingerprints are public; never include key/password data.
        raise ValueError(
            f"APK signer does not match the persistent release certificate: "
            f"observed {signers}, expected {expected}"
        )
    return expected


def package(apk, output, certificate, root=ROOT):
    info = metadata(root)
    if not apk.is_file():
        raise ValueError(f"APK not found: {apk}")
    identity = read_apk_identity(apk, find_tool("aapt2"))
    if identity != ("dev.oleniy.music", info["build_number"], info["version"]):
        raise ValueError(f"APK identity {identity} does not match release source")
    signer = verify_signer(apk, find_tool("apksigner"), certificate)
    subprocess.run(
        ["python3", str(root / "scripts/verify-media-apk.py"), str(apk),
         "--aapt2", find_tool("aapt2")],
        check=True,
    )
    commit = subprocess.check_output(
        ["git", "-C", str(root), "rev-parse", "HEAD"], text=True
    ).strip()
    output.mkdir(parents=True, exist_ok=True)
    name = f"Oleniy-Music-{info['version']}.apk"
    destination = output / name
    if destination.exists():
        raise ValueError(f"Refusing to overwrite existing artifact: {destination}")
    shutil.copyfile(apk, destination)
    with destination.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    (output / f"{name}.sha256").write_text(f"{digest}  {name}\n")
    manifest = {
        **info, "application_id": identity[0], "source_commit": commit,
        "apk": name, "bytes": destination.stat().st_size,
        "sha256": digest, "certificate_sha256": signer,
    }
    (output / f"Oleniy-Music-{info['version']}.json").write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n"
    )
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    meta = commands.add_parser("metadata")
    meta.add_argument("--github-output", type=Path)
    meta.add_argument("--previous-manifest", type=Path)
    bundle = commands.add_parser("package")
    bundle.add_argument("--apk", type=Path, required=True)
    bundle.add_argument("--output", type=Path, required=True)
    bundle.add_argument("--certificate", required=True)
    args = parser.parse_args()
    try:
        if args.command == "metadata":
            data = metadata()
            if args.previous_manifest:
                check_previous(data, json.loads(args.previous_manifest.read_text()))
            if args.github_output:
                with args.github_output.open("a") as stream:
                    for key, value in data.items():
                        stream.write(f"{key}={value}\n")
        else:
            data = package(args.apk, args.output, args.certificate)
        print(json.dumps(data, ensure_ascii=False, indent=2))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Release validation failed: {error}\n")


if __name__ == "__main__":
    main()
