import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "android_release", Path(__file__).resolve().parents[1] / "android-release.py"
)
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class ReleaseMetadataTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        (self.root / "flutter/lib/services").mkdir(parents=True)
        self.write_versions("1.3.4+16", "1.3.4")

    def write_versions(self, pubspec, updates):
        (self.root / "flutter/pubspec.yaml").write_text(f"name: test\nversion: {pubspec}\n")
        (self.root / "flutter/lib/services/app_updates.dart").write_text(
            f"static const currentVersion = '{updates}';\n"
        )

    def test_extracts_version_code_and_release_tag(self):
        self.assertEqual(release.metadata(self.root, "refs/heads/penis"),
                         {"version": "1.3.4", "build_number": 16, "tag": "android-v1.3.4"})

    def test_matching_tag_is_allowed(self):
        self.assertEqual(release.metadata(self.root, "refs/tags/android-v1.3.4")["version"],
                         "1.3.4")

    def test_wrong_tag_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "Tag must be"):
            release.metadata(self.root, "refs/tags/android-v1.3.5")

    def test_stale_in_app_version_is_rejected(self):
        self.write_versions("1.3.5+17", "1.3.4")
        with self.assertRaisesRegex(ValueError, "AppUpdates"):
            release.metadata(self.root, "")

    def test_stale_updater_build_is_rejected_even_with_matching_version(self):
        source = self.root / "flutter/lib/services/app_updates.dart"
        source.write_text("static const currentVersion = '1.3.4';\nstatic const currentBuild = 15;\n")
        with self.assertRaisesRegex(ValueError, "currentBuild"):
            release.metadata(self.root, "")

    def test_server_branch_without_legacy_updater_uses_pubspec(self):
        (self.root / "flutter/lib/services/app_updates.dart").unlink()
        self.assertEqual(
            release.metadata(self.root, "refs/heads/feat/server-roles-recommendations"),
            {"version": "1.3.4", "build_number": 16, "tag": "android-v1.3.4"},
        )

    def test_invalid_versions_are_rejected(self):
        for version in ("1.3.4", "1.3+16", "1.3.4+0", "1.3.4+2147483647",
                        "1.3.4-beta+16", "1.3.4+16;echo injected"):
            with self.subTest(version=version), self.assertRaises(ValueError):
                self.write_versions(version, "1.3.4")
                release.metadata(self.root, "")

    def test_new_version_requires_larger_android_version_code(self):
        with self.assertRaisesRegex(ValueError, "versionCode"):
            release.check_previous(
                {"version": "1.3.5", "build_number": 16},
                {"version": "1.3.4", "build_number": 16},
            )

    def test_old_release_cannot_replace_latest(self):
        with self.assertRaisesRegex(ValueError, "must be newer"):
            release.check_previous(
                {"version": "1.3.3", "build_number": 17},
                {"version": "1.3.4", "build_number": 16},
            )

    def test_upgrade_order_allows_new_version_and_code(self):
        release.check_previous(
            {"version": "1.3.5", "build_number": 17},
            {"version": "1.3.4", "build_number": 16},
        )


class ReleaseArtifactTests(unittest.TestCase):
    def test_pinned_toolchain_does_not_pick_a_different_installed_version(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for version in ("36.0.0", "37.0.0"):
                tool = root / "build-tools" / version / "apksigner"
                tool.parent.mkdir(parents=True)
                tool.touch()
            with patch.dict(os.environ, {"ANDROID_HOME": directory,
                                         "ANDROID_BUILD_TOOLS_VERSION": "36.0.0"}):
                self.assertEqual(release.find_tool("apksigner"),
                                 str(root / "build-tools/36.0.0/apksigner"))

    def test_missing_pinned_tool_does_not_fall_back_to_path(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict(
            os.environ, {"ANDROID_HOME": directory, "ANDROID_BUILD_TOOLS_VERSION": "36.0.0"}
        ):
            with self.assertRaisesRegex(ValueError, "Pinned Android tool"):
                release.find_tool("apksigner")

    @patch.object(release.subprocess, "check_output")
    def test_reads_actual_apk_package_and_version(self, command):
        command.return_value = "package: name='dev.oleniy.music' versionCode='16' versionName='1.3.4'\n"
        self.assertEqual(release.read_apk_identity(Path("app.apk"), "aapt2"),
                         ("dev.oleniy.music", 16, "1.3.4"))

    @patch.object(release.subprocess, "check_output")
    def test_signed_with_expected_certificate(self, command):
        digest = "ab" * 32
        command.return_value = f"Signer #1 certificate SHA-256 digest: {digest}\n"
        self.assertEqual(release.verify_signer(Path("app.apk"), "apksigner",
                                             ":".join(["AB"] * 32)), digest)

    @patch.object(release.subprocess, "check_output")
    def test_changed_signer_cannot_be_published(self, command):
        command.return_value = f"Signer #1 certificate SHA-256 digest: {'cd' * 32}\n"
        with self.assertRaisesRegex(ValueError, "signer does not match"):
            release.verify_signer(Path("app.apk"), "apksigner", "ab" * 32)

    @patch.object(release.subprocess, "check_output")
    def test_invalid_signature_aborts_packaging(self, command):
        command.side_effect = subprocess.CalledProcessError(1, "apksigner")
        with self.assertRaises(subprocess.CalledProcessError):
            release.verify_signer(Path("app.apk"), "apksigner", "ab" * 32)

    def test_invalid_fingerprint_is_rejected_before_invoking_tools(self):
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            release.verify_signer(Path("app.apk"), "apksigner", "not-a-certificate")


if __name__ == "__main__":
    unittest.main()
