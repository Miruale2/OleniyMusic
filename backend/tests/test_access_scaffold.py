from pathlib import Path
import yaml

ROOT = Path(__file__).resolve().parents[2]


def test_access_service_is_opt_in_and_loopback_only():
    base = yaml.safe_load((ROOT / "compose.yaml").read_text())
    overlay = yaml.safe_load((ROOT / "compose.access.yaml").read_text())
    assert "access" not in base["services"]
    service = overlay["services"]["access"]
    assert service["ports"] == ["127.0.0.1:8082:8000"]
    assert service["networks"] == ["private"]
    assert service["command"][1] == "music.access:app"
    assert "MEDIA_ROOT" not in service["environment"]


def test_debug_package_is_separate_but_release_identity_is_preserved():
    gradle = (ROOT / "flutter/android/app/build.gradle.kts").read_text()
    assert 'applicationId = "dev.oleniy.music"' in gradle
    assert 'applicationIdSuffix = ".debug"' in gradle
    assert 'versionNameSuffix = "-debug"' in gradle
