from pathlib import Path
import unittest

import yaml


class ReleaseWorkflowTests(unittest.TestCase):
    def test_release_tests_install_yaml_explicitly(self):
        root = Path(__file__).resolve().parents[2]
        for platform in ("android", "apple", "desktop"):
            with self.subTest(platform=platform):
                workflow = yaml.safe_load(
                    (root / f".github/workflows/{platform}-release.yml").read_text()
                )
                for job in workflow["jobs"].values():
                    steps = job.get("steps", [])
                    testing = [i for i, step in enumerate(steps)
                               if "unittest discover" in step.get("run", "")]
                    if not testing:
                        continue
                    installing = [i for i, step in enumerate(steps)
                                  if "pip install PyYAML==6.0.4" in step.get("run", "")]
                    self.assertTrue(installing, "fresh runners need PyYAML")
                    self.assertLessEqual(min(installing), min(testing))

    def test_apple_desktop_rebuilds_pin_source_in_build_and_publish(self):
        root = Path(__file__).resolve().parents[2]
        for platform in ("apple", "desktop"):
            with self.subTest(platform=platform):
                workflow = yaml.safe_load(
                    (root / f".github/workflows/{platform}-release.yml").read_text()
                )
                for name in ("build", "publish"):
                    steps = workflow["jobs"][name]["steps"]
                    checkout = next(s for s in steps if s.get("uses", "").startswith("actions/checkout@"))
                    self.assertIn("inputs.source_ref", checkout["with"]["ref"])
                    revision = next(s for s in steps if s.get("name") == "Verify source revision")
                    self.assertIn("inputs.source_sha", revision["env"]["EXPECTED_SHA"])

    def test_published_platforms_are_not_rebuilt(self):
        root = Path(__file__).resolve().parents[2]
        for platform in ("apple", "desktop"):
            with self.subTest(platform=platform):
                workflow = yaml.safe_load(
                    (root / f".github/workflows/{platform}-release.yml").read_text()
                )
                steps = workflow["jobs"]["build"]["steps"]
                check = next(i for i, s in enumerate(steps) if s.get("id") == "existing")
                for step in steps[check + 1:]:
                    self.assertIn("steps.existing.outputs.build == 'true'", step.get("if", ""), step)
