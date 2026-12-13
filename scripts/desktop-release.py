#!/usr/bin/env python3
"""Package complete Windows/Linux Flutter bundles, then append release assets."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("apple_release", ROOT / "scripts/apple-release.py")
apple = importlib.util.module_from_spec(spec)
spec.loader.exec_module(apple)


def check_binary(binary, platform):
    with binary.open("rb") as stream:
        header = stream.read(64)
        if platform == "windows-x64":
            if header[:2] != b"MZ" or len(header) < 64:
                raise ValueError("Windows bundle has no PE executable")
            stream.seek(struct.unpack_from("<I", header, 60)[0])
            pe = stream.read(6)
            if pe[:4] != b"PE\0\0" or pe[4:] != b"\x64\x86":
                raise ValueError("Expected a Windows AMD64 PE executable")
        elif (header[:6] != b"\x7fELF\x02\x01" or len(header) < 20
              or struct.unpack_from("<H", header, 18)[0] != 62):
            raise ValueError("Expected a Linux x86_64 ELF executable")


def validate_bundle(bundle, platform):
    if not bundle.is_dir():
        raise ValueError(f"Build bundle is missing: {bundle}")
    binary = bundle / ("oleniy_music.exe" if platform == "windows-x64" else "oleniy_music")
    check_binary(binary, platform)
    required = ["data/icudtl.dat", "data/flutter_assets"]
    required += (["flutter_windows.dll", "msvcp140.dll", "vcruntime140.dll"]
                 if platform == "windows-x64" else ["lib/libflutter_linux_gtk.so", "lib/libapp.so"])
    for relative in required:
        if not (bundle / relative).exists():
            raise ValueError(f"Incomplete desktop bundle: {relative}")
    if platform == "windows-x64" and not any("mpv" in p.name.lower() for p in bundle.rglob("*.dll")):
        raise ValueError("Windows audio runtime (mpv DLL) is missing")
    for path in bundle.rglob("*"):
        if path.is_symlink() and not path.resolve().is_relative_to(bundle.resolve()):
            raise ValueError(f"Bundle symlink escapes the bundle: {path}")
        if path.suffix.lower() in (".p12", ".pem", ".keystore", ".jks"):
            raise ValueError("Private key material must not enter desktop archives")
    return binary


def checksum(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def installer_definition(stage, output, prefix, version):
    # Paths come from our temporary staging/build directories, never user metadata.
    def quote(path):
        return str(path.resolve()).replace('"', '""')
    return f'''[Setup]
AppId=dev.oleniy.music
AppName=Oleniy Music
AppVersion={version}
DefaultDirName={{localappdata}}\\Programs\\Oleniy Music
DefaultGroupName=Oleniy Music
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={quote(output)}
OutputBaseFilename={prefix}-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={{app}}\\oleniy_music.exe
[Files]
Source: "{quote(stage)}\\*"; DestDir: "{{app}}"; Flags: ignoreversion recursesubdirs createallsubdirs
[Icons]
Name: "{{group}}\\Oleniy Music"; Filename: "{{app}}\\oleniy_music.exe"
Name: "{{userdesktop}}\\Oleniy Music"; Filename: "{{app}}\\oleniy_music.exe"; Tasks: desktopicon
[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked
[Run]
Filename: "{{app}}\\oleniy_music.exe"; Description: "Launch Oleniy Music"; Flags: nowait postinstall skipifsilent
'''


def package(bundle, platform, output, iscc=None):
    validate_bundle(bundle, platform)
    metadata = apple.metadata_module.metadata(ref="")
    version = metadata["version"]
    prefix = f"Oleniy-Music-{version}-{platform}"
    output.mkdir(parents=True, exist_ok=True)
    if list(output.glob(prefix + "*")):
        raise ValueError("Refusing to overwrite packaged desktop files")
    with tempfile.TemporaryDirectory(prefix="oleniy-desktop-") as temporary:
        stage = Path(temporary) / "Oleniy Music"
        shutil.copytree(bundle, stage, symlinks=True)
        if platform == "windows-x64":
            installation = ("Windows 10/11 x64: run the Setup.exe, or extract the ENTIRE ZIP and open "
                            "oleniy_music.exe. Keep data and all DLL files beside it. "
                            "Executable is not Authenticode-signed; Windows may show SmartScreen.")
        else:
            installation = ("Linux x86_64 (built on Ubuntu 22.04, glibc 2.35+). Extract the archive and run "
                            "./start-oleniy-music.sh. Requires GTK3, libsecret, libmpv and a desktop Secret "
                            "Service/keyring. Ubuntu 22.04: sudo apt install libgtk-3-0 libsecret-1-0 libmpv1 "
                            "gnome-keyring (on Ubuntu 24.04 use libmpv2 instead of libmpv1). "
                            "Keep lib/ and data/ beside the executable.")
            launcher = stage / "start-oleniy-music.sh"
            launcher.write_text('#!/bin/sh\nset -eu\nAPP_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)\n'
                                'export LD_LIBRARY_PATH="$APP_DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"\n'
                                # libflutter exports its own unwinder, which crashes mpv's LuaJIT (seen on Arch).
                                'export LD_PRELOAD="libgcc_s.so.1${LD_PRELOAD:+:$LD_PRELOAD}"\n'
                                'exec "$APP_DIR/oleniy_music" "$@"\n')
            launcher.chmod(0o755)
            (stage / "oleniy_music").chmod(0o755)
            shutil.copyfile(ROOT / "flutter/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png",
                            stage / "oleniy-music.png")
            (stage / "dev.oleniy.music.desktop").write_text(
                '[Desktop Entry]\nType=Application\nName=Oleniy Music\n'
                'Comment=Music player\nExec=oleniy_music\nIcon=oleniy-music\n'
                'Terminal=false\nCategories=AudioVideo;Audio;Player;\n'
            )
        (stage / "README.txt").write_text(f"Oleniy Music {version}\n\n{installation}\n", encoding="utf-8")
        if platform == "windows-x64":
            archive = output / f"{prefix}.zip"
            with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as destination:
                for path in sorted(stage.rglob("*")):
                    if path.is_file():
                        destination.write(path, Path(stage.name) / path.relative_to(stage))
            if not iscc or not iscc.is_file():
                raise ValueError("Inno Setup compiler is required for the Windows Setup.exe")
            definition = Path(temporary) / "setup.iss"
            definition.write_text(installer_definition(stage, output, prefix, version), encoding="utf-8-sig")
            subprocess.run([str(iscc), str(definition)], check=True)
            setup = output / f"{prefix}-Setup.exe"
            # Inno's installer loader may be PE32 even for a strictly x64 app.
            with setup.open("rb") as stream:
                if stream.read(2) != b"MZ":
                    raise ValueError("Installer is not an executable")
            files = [archive, setup]
        else:
            archive = output / f"{prefix}.tar.gz"
            with tarfile.open(archive, "w:gz") as destination:
                destination.add(stage, arcname=stage.name)
            files = [archive]
    manifest = {
        **metadata, "platform": platform, "architecture": "x86_64",
        "source_commit": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
        "installation": installation, "signing": "unsigned" if platform == "windows-x64" else "not applicable",
        "assets": [{"name": f.name, "bytes": f.stat().st_size, "sha256": checksum(f)} for f in files],
    }
    for f in files:
        (output / f"{f.name}.sha256").write_text(f"{checksum(f)}  {f.name}\n")
    (output / f"{prefix}.json").write_text(json.dumps(manifest, indent=2) + "\n")
    (output / f"{prefix}-README.txt").write_text(f"Oleniy Music {version}\n{installation}\n")
    print(json.dumps(manifest, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("package", "publish"):
        command = commands.add_parser(name)
        command.add_argument("--platform", choices=("windows-x64", "linux-x64"), required=True)
        command.add_argument("--output", type=Path, required=True)
        if name == "package":
            command.add_argument("--bundle", type=Path, required=True)
            command.add_argument("--iscc", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "package":
            package(args.bundle, args.platform, args.output, args.iscc)
        else:
            # The immutable publisher checks every uploaded digest and never
            # replaces Android/Apple or an existing desktop asset.
            apple.publish(args.output, args.platform)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Desktop release failed: {error}\n")


if __name__ == "__main__":
    main()
