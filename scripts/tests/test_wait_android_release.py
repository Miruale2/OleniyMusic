import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location(
    "wait_release", Path(__file__).resolve().parents[1] / "wait-android-release.py"
)
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class ReleasePublicationTests(unittest.TestCase):
    def setUp(self):
        self.expected = {"version": "1.4.0", "build_number": 22, "tag": "android-v1.4.0"}
        self.manifest = {**self.expected, "source_commit": "a" * 64,
                         "application_id": "dev.oleniy.music"}

    def test_exact_release_is_accepted(self):
        release.validate_manifest(self.manifest, self.expected, "a" * 64)

    def test_other_source_commit_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "different source commit"):
            release.validate_manifest(self.manifest, self.expected, "b" * 64)

    def test_other_version_build_or_tag_is_rejected(self):
        for name in self.expected:
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, name):
                release.validate_manifest({**self.manifest, name: "wrong"},
                                          self.expected, "a" * 64)

    def test_other_package_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "application ID"):
            release.validate_manifest({**self.manifest, "application_id": "other.app"},
                                      self.expected, "a" * 64)
