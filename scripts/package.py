#!/usr/bin/env python3
"""Package only source and the APK, never caches, local paths, secrets or media."""
import hashlib
import shutil
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

root = Path(__file__).resolve().parents[1]
dist = root / "dist"
apk = dist / "oleniy-penis-mvp.apk"
if not apk.is_file():
    raise SystemExit("Build the APK first: bash scripts/build-apk.sh")
ignored = {".gradle", ".gradle-user-home", ".kotlin", "build", "__pycache__", ".pytest_cache"}
sources = [
    root / name for name in [
        "README.md", "VERIFICATION.md", "ANDROID_DESIGN.md", "DEMO_LICENSE.txt", "LICENSE", ".gitignore",
        ".dockerignore", "compose.yaml",
    ]
]
for directory in ["android", "backend", "gateway", "k8s", "scripts"]:
    for file in (root / directory).rglob("*"):
        relative = file.relative_to(root)
        if (file.is_file() and not any(part in ignored for part in relative.parts)
                and file.name != "local.properties"):
            sources.append(file)
sources += [apk, dist / "oleniy-penis-mvp.apk.sha256"]
archive_path = dist / "oleniy-penis-mvp-project.zip"
with ZipFile(archive_path, "w", compression=ZIP_DEFLATED) as archive:
    for file in sorted(sources):
        archive.write(file, "oleniy-penis/" + file.relative_to(root).as_posix())
with ZipFile(archive_path) as archive:
    assert archive.testzip() is None
    assert all("/.env" not in name and "/local.properties" not in name for name in archive.namelist())
downloads = Path.home() / "Downloads"
downloads.mkdir(exist_ok=True)
destination = downloads / "Oleniy-Penis-0.5.0.apk"
if destination.exists() and hashlib.sha256(destination.read_bytes()).digest() != hashlib.sha256(apk.read_bytes()).digest():
    raise SystemExit("Downloads/Oleniy-Penis-0.5.0.apk already exists with different content; not overwritten.")
if not destination.exists():
    with destination.open("xb") as output, apk.open("rb") as source:
        shutil.copyfileobj(source, output)
print("APK:", destination)
print("Project:", archive_path)
print("SHA-256:", hashlib.sha256(apk.read_bytes()).hexdigest())
