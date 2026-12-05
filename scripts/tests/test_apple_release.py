import importlib.util
import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "apple_release", Path(__file__).resolve().parents[1] / "apple-release.py"
)
apple = importlib.util.module_from_spec(spec)
spec.loader.exec_module(apple)


class AppleBundleTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def bundle(self, platform="ios", **overrides):
        app = self.root / "Music.app"
        folder = app / "Contents" if platform == "macos" else app
        folder.mkdir(parents=True, exist_ok=True)
        info = {"CFBundleIdentifier": "dev.oleniy.music", "CFBundleVersion": "16",
                "CFBundleShortVersionString": "1.3.4", "CFBundleExecutable": "Music",
                "CFBundleSupportedPlatforms": ["iPhoneOS"]}
        info.update(overrides)
        with (folder / "Info.plist").open("wb") as stream:
            plistlib.dump(info, stream)
        binary = folder / "MacOS/Music" if platform == "macos" else folder / "Music"
        binary.parent.mkdir(parents=True, exist_ok=True)
        binary.write_bytes(b"binary fixture")
        binary.chmod(0o755)
        return app

    def test_device_bundle_is_validated(self):
        app = self.bundle()
        info, binary = apple.inspect_bundle(app, "ios", "1.3.4", 16)
        self.assertEqual(info["CFBundleIdentifier"], "dev.oleniy.music")
        self.assertTrue(os.access(binary, os.X_OK))

    def test_simulator_cannot_be_published_as_iphone(self):
        app = self.bundle(CFBundleSupportedPlatforms=["iPhoneSimulator"])
        with self.assertRaisesRegex(ValueError, "not a simulator"):
            apple.inspect_bundle(app, "ios", "1.3.4", 16)

    def test_stale_bundle_version_is_rejected(self):
        app = self.bundle(CFBundleVersion="15")
        with self.assertRaisesRegex(ValueError, "identity mismatch"):
            apple.inspect_bundle(app, "ios", "1.3.4", 16)

    def test_missing_executable_is_rejected(self):
        app = self.bundle()
        (app / "Music").unlink()
        with self.assertRaisesRegex(ValueError, "executable binary"):
            apple.inspect_bundle(app, "ios", "1.3.4", 16)

    def test_macos_contents_layout_is_validated(self):
        app = self.bundle("macos")
        _, binary = apple.inspect_bundle(app, "macos", "1.3.4", 16)
        self.assertEqual(binary, app / "Contents/MacOS/Music")

    def test_bundle_executable_cannot_escape_bundle(self):
        app = self.bundle(CFBundleExecutable="../Music")
        with self.assertRaisesRegex(ValueError, "executable name"):
            apple.inspect_bundle(app, "ios", "1.3.4", 16)

    @patch.object(apple, "gh")
    def test_published_asset_is_immutable(self, gh):
        archive = self.root / "Oleniy-Music-1.3.4-ios-unsigned.ipa"
        archive.write_bytes(b"fixture")
        manifest = self.root / "Oleniy-Music-1.3.4-ios.json"
        manifest.write_text(json.dumps({"assets": [{"name": archive.name,
                                                   "sha256": apple.checksum(archive)}]}))
        gh.return_value = json.dumps([[{"tag_name": "android-v1.3.4", "id": 123,
                                      "draft": False, "assets": [{"name": archive.name,
                                                                   "digest": "sha256:different"}]}]])
        with patch.object(apple.metadata_module, "metadata", return_value={
            "version": "1.3.4", "build_number": 16, "tag": "android-v1.3.4"
        }):
            with self.assertRaisesRegex(ValueError, "Already published asset differs"):
                apple.publish(self.root, "ios")
        self.assertEqual(gh.call_count, 1)


if __name__ == "__main__":
    unittest.main()
