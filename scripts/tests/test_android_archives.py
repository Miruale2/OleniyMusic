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
        gh.side_effect = ["[]", '{"object":{"type":"commit","sha":"' + "a" * 40 + '"}}',
                          '{"id":123}', '{"id":123,"assets":[]}', None, '{"id":123,"assets":[]}']
        with self.assertRaisesRegex(ValueError, "leaving draft"):
            archives.publish(self.manifest, "owner/repository")
        self.assertFalse(any("PATCH" in call.args for call in gh.call_args_list))

    @patch.object(archives, "gh")
    def test_archive_tag_must_match_documented_source(self, gh):
        self.save()
        gh.side_effect = ["[]", '{"object":{"type":"commit","sha":"' + "b" * 40 + '"}}']
        with self.assertRaisesRegex(ValueError, "documented target"):
            archives.publish(self.manifest, "owner/repository")
        self.assertFalse(any("POST" in call.args for call in gh.call_args_list))

    @patch.object(archives.time, "sleep")
    @patch.object(archives.subprocess, "check_output")
    def test_safe_read_can_retry_connection_failure(self, command, sleep):
        import subprocess
        command.side_effect = [subprocess.CalledProcessError(1, "gh"), "[]"]
        self.assertEqual(archives.gh("api", "repos/owner/repo/releases", capture=True), "[]")
        self.assertEqual(command.call_count, 2)
        sleep.assert_called_once()

    @patch.object(archives.time, "sleep")
    @patch.object(archives.subprocess, "check_output")
    def test_release_creation_is_not_blindly_retried(self, command, sleep):
        import subprocess
        command.side_effect = subprocess.CalledProcessError(1, "gh")
        with self.assertRaises(subprocess.CalledProcessError):
            archives.gh("api", "--method", "POST", "repos/owner/repo/releases", capture=True)
        self.assertEqual(command.call_count, 1)
        sleep.assert_not_called()


if __name__ == "__main__":
    unittest.main()
