import importlib.util
import os
from pathlib import Path
import struct
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    "desktop_release", Path(__file__).resolve().parents[1] / "desktop-release.py"
)
desktop = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desktop)


class DesktopBundleTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def fixture(self, platform):
        bundle = self.root / "bundle"
        (bundle / "data/flutter_assets").mkdir(parents=True)
        (bundle / "data/icudtl.dat").write_bytes(b"fixture")
        if platform == "windows-x64":
            header = bytearray(128)
            header[:2] = b"MZ"
            struct.pack_into("<I", header, 60, 64)
            header[64:70] = b"PE\0\0\x64\x86"
            binary = bundle / "oleniy_music.exe"
            binary.write_bytes(header)
            for name in ("flutter_windows.dll", "msvcp140.dll", "vcruntime140.dll", "mpv-2.dll"):
                (bundle / name).write_bytes(b"fixture")
        else:
            header = bytearray(64)
            header[:6] = b"\x7fELF\x02\x01"
            struct.pack_into("<H", header, 18, 62)
            binary = bundle / "oleniy_music"
            binary.write_bytes(header)
            binary.chmod(0o755)
            (bundle / "lib").mkdir()
            for name in ("libflutter_linux_gtk.so", "libapp.so"):
                (bundle / "lib" / name).write_bytes(b"fixture")
        return bundle

    def test_windows_bundle_contains_runtime_and_assets(self):
        bundle = self.fixture("windows-x64")
        self.assertEqual(desktop.validate_bundle(bundle, "windows-x64"), bundle / "oleniy_music.exe")

    def test_lone_exe_cannot_be_distributed_as_a_working_bundle(self):
        bundle = self.fixture("windows-x64")
        (bundle / "flutter_windows.dll").unlink()
        with self.assertRaisesRegex(ValueError, "Incomplete desktop bundle"):
            desktop.validate_bundle(bundle, "windows-x64")

    def test_windows_audio_runtime_is_required(self):
        bundle = self.fixture("windows-x64")
        (bundle / "mpv-2.dll").unlink()
        with self.assertRaisesRegex(ValueError, "audio runtime"):
            desktop.validate_bundle(bundle, "windows-x64")

    def test_linux_executable_and_aot_library_are_required(self):
        bundle = self.fixture("linux-x64")
        desktop.validate_bundle(bundle, "linux-x64")
        (bundle / "lib/libapp.so").unlink()
        with self.assertRaisesRegex(ValueError, "Incomplete desktop bundle"):
            desktop.validate_bundle(bundle, "linux-x64")

    def test_wrong_binary_architecture_is_rejected(self):
        bundle = self.fixture("linux-x64")
        binary = bundle / "oleniy_music"
        header = bytearray(binary.read_bytes())
        struct.pack_into("<H", header, 18, 183)
        binary.write_bytes(header)
        with self.assertRaisesRegex(ValueError, "x86_64 ELF"):
            desktop.validate_bundle(bundle, "linux-x64")

    def test_private_keys_are_not_bundled(self):
        bundle = self.fixture("linux-x64")
        (bundle / "accidental-key.pem").write_bytes(b"private fixture")
        with self.assertRaisesRegex(ValueError, "Private key material"):
            desktop.validate_bundle(bundle, "linux-x64")

    @unittest.skipIf(os.name == "nt", "symlink creation requires special Windows permission")
    def test_symlink_cannot_export_files_outside_bundle(self):
        bundle = self.fixture("linux-x64")
        (bundle / "secret").symlink_to(self.root / "outside")
        with self.assertRaisesRegex(ValueError, "symlink escapes"):
            desktop.validate_bundle(bundle, "linux-x64")

    def test_installer_is_per_user_and_includes_the_entire_bundle(self):
        text = desktop.installer_definition(self.root, self.root, "Music", "1.3.6")
        self.assertIn("PrivilegesRequired=lowest", text)
        self.assertIn("recursesubdirs", text)
        self.assertIn("ArchitecturesAllowed=x64compatible", text)
        self.assertIn("AppVersion=1.3.6", text)


if __name__ == "__main__":
    unittest.main()
