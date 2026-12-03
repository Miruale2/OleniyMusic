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
import time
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
    # GET/PATCH and clobbering assets of an unpublished draft are retry-safe.
    # Never blindly retry POST /releases: its response may have been lost after
    # creation; the next invocation must discover the draft by listing releases.
    method = args[args.index("--method") + 1] if "--method" in args else "GET"
    retry_safe = (args[0] == "api" and method in ("GET", "PATCH")) or args[:2] == ("release", "upload")
    for attempt in range(4):
        try:
            return subprocess.check_output(["gh", *args], text=True) if capture else subprocess.run(
                ["gh", *args], check=True
            )
        except subprocess.CalledProcessError:
            if not retry_safe or attempt == 3:
                raise
            print(f"Retrying GitHub {method} operation after a failed request ({attempt + 1}/3)",
                  flush=True)
            time.sleep(2 ** (attempt + 1))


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
            # Historical tags must already point to the documented source/base
            # commit. Omitting target_commitish on an EXISTING tag avoids gh's
            # extra workflow-scope requirement for historical workflow commits.
            ref = json.loads(gh("api", f"repos/{repository}/git/ref/tags/{tag}", capture=True))
            if ref["object"]["type"] != "commit" or ref["object"]["sha"] != entry["target"]:
                raise ValueError(f"Archive tag {tag} does not match its documented target")
            title = f"Олений Music {entry['version']}" + (" · архив" if entry.get("archive") else "")
            created = json.loads(gh(
                "api", "--method", "POST", f"repos/{repository}/releases",
                "-f", f"tag_name={tag}", "-f", f"name={title}",
                "-F", "draft=true", "-F", "prerelease=false",
                "-F", f"body=@{notes}", capture=True,
            ))
            release_id = created["id"]
        else:
            release_id = existing[tag]["id"]
        remote = json.loads(gh("api", f"repos/{repository}/releases/{release_id}", capture=True))
        uploaded_by_name = {a["name"]: a for a in remote["assets"]}
        pending = []
        for path in (apk, checksum, metadata):
            with path.open("rb") as stream:
                digest = "sha256:" + hashlib.file_digest(stream, "sha256").hexdigest()
            asset = uploaded_by_name.get(path.name, {})
            if asset.get("size") != path.stat().st_size or asset.get("digest") != digest:
                pending.append(str(path))
        if pending:
            gh("release", "upload", tag, "--repo", repository, "--clobber", *pending)
        # The /releases/tags endpoint does not resolve drafts. Use their ID.
        remote = json.loads(gh("api", f"repos/{repository}/releases/{release_id}", capture=True))
        assets = remote["assets"]
        expected_assets = {p.name: p.stat().st_size for p in (apk, checksum, metadata)}
        uploaded = {a["name"]: a["size"] for a in assets}
        if any(uploaded.get(name) != size for name, size in expected_assets.items()):
            raise ValueError(f"Release {tag} asset upload is incomplete; leaving draft")
        gh("api", "--method", "PATCH", f"repos/{repository}/releases/{remote['id']}",
           "-F", "draft=false", "-f",
           "make_latest=false" if entry.get("archive") else "make_latest=true", "--silent")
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
