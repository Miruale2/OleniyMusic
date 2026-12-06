import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location(
    "native_gate", Path(__file__).resolve().parents[1] / "wait-native-validation.py"
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class NativeReleaseGateTests(unittest.TestCase):
    def test_missing_or_running_native_job_is_not_a_pass(self):
        self.assertEqual(module.validation_state([]), "pending")
        self.assertEqual(module.validation_state([
            {"name": "verify", "status": "completed", "conclusion": "success"},
            {"name": "android-integration", "status": "in_progress", "conclusion": None},
        ]), "pending")

    def test_native_crash_skip_or_cancel_blocks_publication(self):
        for conclusion in ("failure", "cancelled", "skipped", "timed_out"):
            with self.subTest(conclusion=conclusion):
                self.assertEqual(module.validation_state([
                    {"name": "verify", "status": "completed", "conclusion": "success"},
                    {"name": "android-integration", "status": "completed", "conclusion": conclusion},
                ]), "failure")

    def test_both_verification_and_native_must_pass(self):
        self.assertEqual(module.validation_state([
            {"name": name, "status": "completed", "conclusion": "success"}
            for name in ("verify", "android-integration")
        ]), "success")
