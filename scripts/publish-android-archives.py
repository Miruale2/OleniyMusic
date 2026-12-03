#!/usr/bin/env python3
"""Publish verified, existing APKs without rebuilding or changing their signer.

The manifest contains releases with version/build_number/tag/target/apk/sha256/
certificate_sha256/notes. APK and notes paths are relative to the manifest.
Requires gh CLI authenticated with contents:write (GITHUB_TOKEN in Actions).
--dry-run validates every artifact without modifying GitHub.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import zipfile


def local_file(root, name):
    path = (root / name).resolve()
    if not path.is_relative_to(root.resolve()) or not path.is_file():
        raise ValueError(f"Artifact path escapes archive or is missing: {name}")
    return path


def validate(manifest):
    data = json.loads(manifest.read_text())
    versions, codes, tags = set(), set(), set()
    for entry in data["releases"]:
        version, code, tag = entry["version"], entry["build_number"], entry["tag"]
        if not re.fullmatch(r"\d+\.\d+\.\d+", version) or not isinstance(code, int) or code < 1:
            raise ValueError("Invalid archive version/build number")
        if tag != f"android-v{version}" or not re.fullmatch(
            r"(?:[a-f0-9]{40}|[a-f0-9]{64})", entry["target"]
        ):
            raise ValueError("Invalid archive tag/source target")
        if version in versions or code in codes or tag in tags:
            raise ValueError("Duplicate archive version/build number/tag")
        versions.add(version)
        codes.add(code)
        tags.add(tag)
        apk = local_file(manifest.parent, entry["apk"])
        local_file(manifest.parent, entry["notes"])
        with apk.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        if digest != entry["sha256"]:
            raise ValueError(f"SHA-256 mismatch for {apk.name}")
        with zipfile.ZipFile(apk) as archive:
            if archive.testzip() or "AndroidManifest.xml" not in archive.namelist():
                raise ValueError(f"Invalid Android APK ZIP: {apk.name}")
        if apk.stat().st_size != entry["bytes"]:
            raise ValueError(f"Size mismatch for {apk.name}")
    return sorted(data["releases"], key=lambda r: tuple(map(int, r["version"].split("."))))


def gh(*args, capture=False):
    return subprocess.check_output(["gh", *args], text=True) if capture else subprocess.run(
        ["gh", *args], check=True
    )


def publish(manifest, repository, dry_run=False):
    entries = validate(manifest)
    if dry_run:
        for entry in entries:
            print(f"Validated {entry['tag']}: {entry['bytes']} bytes, SHA-256 {entry['sha256']}")
        return
    # Fetch all pages in a single JSON array. A network/auth failure must abort,
    # never be mistaken for a release that does not exist.
    pages = json.loads(gh("api", "--paginate", "--slurp",
                         f"repos/{repository}/releases?per_page=100", capture=True))
    existing = {r["tag_name"]: r for page in pages for r in page}
    for entry in entries:
        tag = entry["tag"]
        if tag in existing and not existing[tag]["draft"]:
            print(f"Preserving already published release {tag}")
            continue
        apk = local_file(manifest.parent, entry["apk"])
        notes = local_file(manifest.parent, entry["notes"])
        checksum = apk.with_name(apk.name + ".sha256")
        checksum.write_text(f"{entry['sha256']}  {apk.name}\n")
        metadata = apk.with_suffix(".json")
        metadata.write_text(json.dumps(entry, indent=2, ensure_ascii=False) + "\n")
        if tag not in existing:
            gh("release", "create", tag, "--repo", repository, "--draft",
               "--target", entry["target"], "--title",
               f"Олений Music {entry['version']}" + (" · архив" if entry.get("archive") else ""),
               "--notes-file", str(notes))
        gh("release", "upload", tag, "--repo", repository, "--clobber",
           str(apk), str(checksum), str(metadata))
        assets = json.loads(gh("release", "view", tag, "--repo", repository,
                              "--json", "assets", capture=True))["assets"]
        expected_assets = {p.name: p.stat().st_size for p in (apk, checksum, metadata)}
        uploaded = {a["name"]: a["size"] for a in assets}
        if any(uploaded.get(name) != size for name, size in expected_assets.items()):
            raise ValueError(f"Release {tag} asset upload is incomplete; leaving draft")
        gh("release", "edit", tag, "--repo", repository, "--draft=false",
           "--latest=false" if entry.get("archive") else "--latest")
        print(f"Published {tag}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--repo", default="Miruale2/OleniyMusic")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", args.repo):
        parser.error("Invalid GitHub owner/repository")
    publish(args.manifest, args.repo, args.dry_run)


if __name__ == "__main__":
    main()
