import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

spec = importlib.util.spec_from_file_location(
    "archives", Path(__file__).resolve().parents[1] / "publish-android-archives.py"
)
archives = importlib.util.module_from_spec(spec)
spec.loader.exec_module(archives)


class ArchivePublicationTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.apk = self.root / "test.apk"
        with zipfile.ZipFile(self.apk, "w") as archive:
            archive.writestr("AndroidManifest.xml", "fixture")
        (self.root / "notes.md").write_text("Archive test")
        self.entry = {
            "version": "1.3.4", "build_number": 16, "tag": "android-v1.3.4",
            "target": "a" * 40, "apk": "test.apk", "notes": "notes.md",
            "sha256": hashlib.sha256(self.apk.read_bytes()).hexdigest(),
            "bytes": self.apk.stat().st_size,
        }
        self.manifest = self.root / "manifest.json"

    def save(self, entries=None):
        self.manifest.write_text(json.dumps({"releases": entries or [self.entry]}))

    @patch.object(archives, "gh")
    def test_dry_run_never_calls_github(self, gh):
        self.save()
        archives.publish(self.manifest, "owner/repository", dry_run=True)
        gh.assert_not_called()

    def test_modified_apk_is_rejected(self):
        self.save()
        self.apk.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            archives.validate(self.manifest)

    def test_path_outside_archive_is_rejected(self):
        self.entry["apk"] = "../other.apk"
        self.save()
        with self.assertRaisesRegex(ValueError, "escapes archive"):
            archives.validate(self.manifest)

    def test_duplicate_versions_are_rejected(self):
        self.save([self.entry, self.entry.copy()])
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            archives.validate(self.manifest)

    @patch.object(archives, "gh")
    def test_published_assets_are_never_replaced(self, gh):
        self.save()
        gh.return_value = '[[{"tag_name":"android-v1.3.4","draft":false}]]'
        archives.publish(self.manifest, "owner/repository")
        self.assertEqual(gh.call_count, 1)

    @patch.object(archives, "gh")
    def test_incomplete_upload_stays_draft(self, gh):
        self.save()
        gh.side_effect = ["[]", None, None, '{"assets":[]}']
        with self.assertRaisesRegex(ValueError, "leaving draft"):
            archives.publish(self.manifest, "owner/repository")
        self.assertFalse(any(call.args[:2] == ("release", "edit")
                             for call in gh.call_args_list))


if __name__ == "__main__":
    unittest.main()
