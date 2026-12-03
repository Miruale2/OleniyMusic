#!/usr/bin/env python3
"""Package real Apple app bundles and append immutable assets to a release."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("release_metadata", ROOT / "scripts/android-release.py")
metadata_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metadata_module)


def inspect_bundle(app, platform, version, build_number):
    plist = app / ("Contents/Info.plist" if platform == "macos" else "Info.plist")
    with plist.open("rb") as stream:
        info = plistlib.load(stream)
    expected = ("dev.oleniy.music", version, str(build_number))
    observed = (info.get("CFBundleIdentifier"), info.get("CFBundleShortVersionString"),
                str(info.get("CFBundleVersion")))
    if expected != observed:
        raise ValueError(f"Apple bundle identity mismatch: {observed}, expected {expected}")
    executable = info.get("CFBundleExecutable", "")
    if not executable or Path(executable).name != executable:
        raise ValueError("Invalid app executable name")
    binary = app / (f"Contents/MacOS/{executable}" if platform == "macos" else executable)
    if not binary.is_file() or not os.access(binary, os.X_OK):
        raise ValueError("Bundle is missing an executable binary")
    if platform == "ios" and "iPhoneOS" not in info.get("CFBundleSupportedPlatforms", []):
        raise ValueError("An iPhone release must contain a device build, not a simulator app")
    return info, binary


def checksum(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def run(*args):
    subprocess.run([str(a) for a in args], check=True)


def package(app, platform, output):
    if sys.platform != "darwin":
        raise ValueError("Apple packaging requires macOS/Xcode; cross-compilation is not supported")
    meta = metadata_module.metadata(ref="")
    info, binary = inspect_bundle(app, platform, meta["version"], meta["build_number"])
    output.mkdir(parents=True, exist_ok=True)
    prefix = f"Oleniy-Music-{meta['version']}-{platform}"
    if list(output.glob(prefix + "*")):
        raise ValueError("Refusing to overwrite existing packaged Apple artifacts")
    files = []
    architectures = subprocess.check_output(["lipo", "-archs", str(binary)], text=True).strip().split()
    if platform == "macos":
        # Preserve the bundle's ad-hoc code signatures and framework symlinks.
        run("codesign", "--verify", "--deep", "--strict", app)
        archive = output / f"{prefix}.zip"
        run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, archive)
        with tempfile.TemporaryDirectory(prefix="oleniy-dmg-") as temporary:
            stage = Path(temporary)
            run("ditto", app, stage / app.name)
            (stage / "Applications").symlink_to("/Applications")
            dmg = output / f"{prefix}.dmg"
            run("hdiutil", "create", "-volname", "Oleniy Music", "-srcfolder", stage,
                "-format", "UDZO", "-ov", dmg)
        files = [archive, dmg]
        signing = "ad-hoc; not Developer-ID-signed or notarized"
        installation = "macOS 12+; unzip/copy app to Applications; Gatekeeper may require Open Anyway"
    else:
        # Explicit unsigned device IPA, suitable for user-provided signing.
        if (app / "embedded.mobileprovision").exists():
            raise ValueError("Unsigned distribution must not contain a private provisioning profile")
        ipa = output / f"{prefix}-unsigned.ipa"
        with tempfile.TemporaryDirectory(prefix="oleniy-ipa-") as temporary:
            stage = Path(temporary)
            (stage / "Payload").mkdir()
            run("ditto", app, stage / "Payload" / app.name)
            run("ditto", "-c", "-k", "--keepParent", stage / "Payload", ipa)
        with zipfile.ZipFile(ipa) as archive:
            if archive.testzip() or not any(n.startswith("Payload/") and n.endswith(".app/Info.plist")
                                            for n in archive.namelist()):
                raise ValueError("IPA Payload is incomplete")
        files = [ipa]
        signing = "unsigned; user must sign before installation"
        installation = "iOS 15+; sign with AltStore/Sideloadly or your Apple development certificate; not TestFlight"
    manifest = {
        "version": meta["version"], "build_number": meta["build_number"], "platform": platform,
        "bundle_identifier": info["CFBundleIdentifier"], "architectures": architectures,
        "source_commit": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
        "signing": signing, "installation": installation,
        "assets": [{"name": p.name, "bytes": p.stat().st_size, "sha256": checksum(p)} for p in files],
    }
    for p in files:
        (output / f"{p.name}.sha256").write_text(f"{checksum(p)}  {p.name}\n")
    (output / f"{prefix}.json").write_text(json.dumps(manifest, indent=2) + "\n")
    (output / f"{prefix}-README.txt").write_text(
        f"Oleniy Music {meta['version']} ({meta['build_number']})\n"
        f"Platform: {platform}\nSigning: {signing}\nInstallation: {installation}\n"
        "Source revision and SHA-256 checksums are in the attached JSON manifest.\n"
    )
    print(json.dumps(manifest, indent=2))


def gh(*args):
    return subprocess.check_output(["gh", *args], text=True)


def publish(directory, platform):
    meta = metadata_module.metadata(ref="")
    repo = os.environ.get("GH_REPO", "Miruale2/OleniyMusic")
    files = sorted(directory.glob(f"Oleniy-Music-{meta['version']}-{platform}*"))
    manifests = [p for p in files if p.suffix == ".json"]
    if len(manifests) != 1:
        raise ValueError("Exactly one Apple artifact manifest is required")
    manifest = json.loads(manifests[0].read_text())
    for asset in manifest["assets"]:
        path = directory / asset["name"]
        if path.name != asset["name"] or checksum(path) != asset["sha256"]:
            raise ValueError("Packaged Apple asset digest mismatch")
    pages = json.loads(gh("api", "--paginate", "--slurp", f"repos/{repo}/releases?per_page=100"))
    releases = [r for page in pages for r in page]
    current = next((r for r in releases if r["tag_name"] == meta["tag"]), None)
    if current is None:
        # Apple jobs may complete before the independent Android job.
        # Use the branch's advertised commit as the explicit source tag.
        sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
        refs = json.loads(gh("api", f"repos/{repo}/git/matching-refs/tags/{meta['tag']}"))
        ref = next((r for r in refs if r["ref"] == f"refs/tags/{meta['tag']}"), None)
        if ref is None:
            gh("api", "--method", "POST", f"repos/{repo}/git/refs",
               "-f", f"ref=refs/tags/{meta['tag']}", "-f", f"sha={sha}")
        notes = ("Apple builds: macOS ZIP/DMG uses ad-hoc signing (not notarized). "
                 "iPhone IPA is unsigned and requires signing with AltStore/Sideloadly. "
                 "See each platform README/JSON for source revision and checksums.")
        current = json.loads(gh("api", "--method", "POST", f"repos/{repo}/releases",
                                "-f", f"tag_name={meta['tag']}", "-f", f"name=Олений Music {meta['version']}",
                                "-f", f"body={notes}", "-F", "draft=true"))
    assets = {a["name"]: a for a in current["assets"]}
    pending = []
    for path in files:
        expected = "sha256:" + checksum(path)
        if path.name in assets:
            if assets[path.name].get("digest") != expected:
                raise ValueError(f"Already published asset differs: {path.name}; bump version")
        else:
            pending.append(str(path))
    if pending:
        # No clobber: Android and already-published Apple files stay immutable.
        gh("release", "upload", meta["tag"], "--repo", repo, *pending)
    remote = json.loads(gh("api", f"repos/{repo}/releases/{current['id']}"))
    uploaded = {a["name"]: a for a in remote["assets"]}
    for p in files:
        if uploaded.get(p.name, {}).get("digest") != "sha256:" + checksum(p):
            raise ValueError(f"Incomplete upload: {p.name}")
    if current["draft"]:
        gh("api", "--method", "PATCH", f"repos/{repo}/releases/{current['id']}",
           "-F", "draft=false", "-f", "make_latest=true")
    print(f"Published {platform}: {remote['html_url']}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("package", "publish"):
        command = commands.add_parser(name)
        command.add_argument("--platform", choices=("macos", "ios"), required=True)
        command.add_argument("--output", type=Path, required=True)
        if name == "package":
            command.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "package":
            package(args.app, args.platform, args.output)
        else:
            publish(args.output, args.platform)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Apple release failed: {error}\n")


if __name__ == "__main__":
    main()
