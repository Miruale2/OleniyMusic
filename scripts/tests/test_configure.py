"""Exercise secret configuration in temporary directories, never in the real checkout."""
import base64
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def run(root, *args):
    return subprocess.run([sys.executable, str(root / "scripts/configure.py"), *args],
                          check=True, capture_output=True, text=True)


def test_configuration():
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        (root / "scripts").mkdir()
        shutil.copyfile(ROOT / "scripts/configure.py", root / "scripts/configure.py")
        run(root)
        initial = (root / ".env").read_text()
        assert "POSTGRES_PASSWORD=" in initial
        assert (root / ".env").stat().st_mode & 0o777 == 0o600
        run(root)
        assert (root / ".env").read_text() == initial
        secret = json.loads(run(root, "--k8s").stdout)["stringData"]
        assert secret["DATABASE_URL"].startswith("postgresql://")
        assert "POSTGRES_PASSWORD" in secret and "MYSQL_PASSWORD" not in secret
        key = base64.urlsafe_b64encode(bytes(range(32))).decode()
        legacy = f"MYSQL_PASSWORD=legacy-password\nMYSQL_ROOT_PASSWORD=legacy-root\nIMPORT_KEY={key}\n"
        (root / ".env").write_text(legacy)
        run(root)
        updated = (root / ".env").read_text()
        assert updated.startswith(legacy)
        assert updated.count("IMPORT_KEY=") == 1
        assert "POSTGRES_PASSWORD=" in updated
        run(root)
        assert (root / ".env").read_text() == updated


if __name__ == "__main__":
    test_configuration()
    print("Configuration checks passed (fresh, repeat, legacy, Kubernetes)")
