#!/usr/bin/env python3
"""Normalize only this profile's bind mounts after a private-umask extraction."""
from pathlib import Path
import stat


def checked(path):
    if path.is_symlink():
        raise ValueError("Monitoring bind mounts must not contain symlinks")
    return path


def prepare(root):
    root = checked(root)
    for name in ("prometheus", "grafana"):
        directory = checked(root / name)
        if not directory.is_dir():
            raise ValueError("Monitoring configuration directory missing")
        children = [directory, *directory.rglob("*")]
        # Validate all paths before changing a permission, never follow links.
        for path in children:
            checked(path)
        for path in children:
            if path.is_dir():
                path.chmod(0o755)
            elif path.is_file():
                path.chmod(0o644)
    caddy = checked(root / "Caddyfile")
    if caddy.is_file():
        caddy.chmod(0o644)
    secrets = checked(root / "secrets")
    if secrets.exists():
        secrets.chmod(0o700)
        for name in ("metrics-token", "grafana-admin-password", "grafana-secret-key"):
            path = checked(secrets / name)
            if path.is_file():
                path.chmod(stat.S_IRUSR | stat.S_IRGRP | stat.S_IROTH)


if __name__ == "__main__":
    prepare(Path(__file__).resolve().parent)
    print("Non-secret mounts readable by container UIDs; secrets directory private.")
