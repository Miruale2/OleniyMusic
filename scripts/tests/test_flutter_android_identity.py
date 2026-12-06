from pathlib import Path
import re
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]


class FlutterAndroidIdentityTests(unittest.TestCase):
    def test_tooling_namespace_and_installed_id_match_without_repackaging_activity(self):
        gradle = (ROOT / "flutter/android/app/build.gradle.kts").read_text(encoding="utf-8")
        namespace = re.search(r'namespace\s*=\s*"([^"]+)"', gradle).group(1)
        app = re.search(r'applicationId\s*=\s*"([^"]+)"', gradle).group(1)
        self.assertEqual(namespace, "dev.oleniy.music")
        self.assertEqual(app, namespace)
        android = "{http://schemas.android.com/apk/res/android}"
        manifest = ET.parse(ROOT / "flutter/android/app/src/main/AndroidManifest.xml")
        name = manifest.find("./application/activity").get(android + "name")
        self.assertEqual(name, "dev.oleniy.oleniy_music.MainActivity")
        source = (ROOT / "flutter/android/app/src/main/kotlin/dev/oleniy/oleniy_music/MainActivity.kt").read_text(encoding="utf-8")
        self.assertIn("package " + name.rsplit(".", 1)[0], source)
