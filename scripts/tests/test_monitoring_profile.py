import importlib.util
import json
import os
from pathlib import Path
import stat
import tempfile
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[2]
DIRECTORY = ROOT / "deploy/production/monitoring"


class MonitoringProfileTests(unittest.TestCase):
    def setUp(self):
        self.overlay = yaml.safe_load(
            (ROOT / "deploy/production/compose.monitoring.yaml").read_text()
        )

    def test_monitoring_has_no_host_bot_socket_or_published_ports(self):
        self.assertTrue(self.overlay["networks"]["monitoring"]["internal"])
        self.assertEqual(set(self.overlay["services"]),
                         {"api", "worker", "importer", "edge", "prometheus", "grafana"})
        for name, service in self.overlay["services"].items():
            with self.subTest(service=name):
                self.assertNotIn("ports", service)
                self.assertNotIn("pid", service)
                self.assertNotIn("privileged", service)
                self.assertNotEqual(service.get("network_mode"), "host")
                text = json.dumps(service)
                for forbidden in ("ctf_bot", "docker.sock", "/proc:", "/sys:", "/var/run"):
                    self.assertNotIn(forbidden, text)

    def test_monitoring_budget_and_unprivileged_filesystem_are_explicit(self):
        limits = {"prometheus": "128m", "grafana": "256m"}
        for name, memory in limits.items():
            service = self.overlay["services"][name]
            self.assertEqual(service["mem_limit"], memory)
            self.assertEqual(service["memswap_limit"], memory)
            self.assertTrue(service["read_only"])
            self.assertEqual(service["cap_drop"], ["ALL"])
            self.assertIn("no-new-privileges:true", service["security_opt"])
            self.assertLessEqual(service["cpus"], .1)
            self.assertGreater(service["oom_score_adj"], 0)
            self.assertEqual(service["networks"], ["monitoring"])

    def test_scrape_authorization_is_not_a_public_or_literal_secret(self):
        for name in ("api", "worker", "importer"):
            service = self.overlay["services"][name]
            self.assertEqual(service["environment"]["METRICS_ADDR"], ":9108")
            self.assertEqual(service["secrets"], ["metrics_token"])
        scrape = yaml.safe_load((DIRECTORY / "prometheus/prometheus.yml").read_text())
        app = next(s for s in scrape["scrape_configs"] if s["job_name"] == "oleniy")
        self.assertEqual(app["authorization"], {"credentials_file": "/run/secrets/metrics_token"})
        self.assertEqual(app["sample_limit"], 5000)
        targets = [target for group in app["static_configs"] for target in group["targets"]]
        self.assertEqual(targets, ["api:9108", "worker:9108", "importer:9108"])

    def test_grafana_keeps_credentials_outside_git_and_disables_anonymous(self):
        env = self.overlay["services"]["grafana"]["environment"]
        self.assertEqual(env["GF_AUTH_ANONYMOUS_ENABLED"], "false")
        self.assertEqual(env["GF_USERS_ALLOW_SIGN_UP"], "false")
        self.assertEqual(env["GF_SECURITY_COOKIE_SECURE"], "true")
        self.assertEqual(env["GF_SECURITY_ADMIN_PASSWORD__FILE"],
                         "/run/secrets/grafana_admin_password")
        self.assertNotIn("GF_SECURITY_ADMIN_PASSWORD", env)
        self.assertEqual(env["GF_SECURITY_SECRET_KEY__FILE"],
                         "/run/secrets/grafana_secret_key")
        self.assertNotIn("GF_SECURITY_SECRET_KEY", env)
        self.assertEqual(env["GF_METRICS_ENABLED"], "false")

    def test_dashboard_matches_deterministic_generator(self):
        spec = importlib.util.spec_from_file_location("dashboard", ROOT / "scripts/generate-monitoring-dashboard.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        document = json.loads((DIRECTORY / "grafana/dashboards/oleniy-overview.json").read_text(encoding="utf-8"))
        self.assertEqual(document, module.dashboard())
        for panel in document["panels"]:
            self.assertEqual(panel["datasource"]["uid"], "oleniy-prometheus")
            for query in panel["targets"]:
                for private in ("user_id", "track_id", "email", "password"):
                    self.assertNotIn(private, query["expr"])

    @unittest.skipIf(os.name == "nt", "production bind mount permission semantics require POSIX")
    def test_private_umask_bind_mounts_are_fixed_without_rotating_credentials(self):
        spec = importlib.util.spec_from_file_location("prepare", DIRECTORY / "prepare-files.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            for directory in ("prometheus", "grafana", "secrets"):
                (root / directory).mkdir(mode=0o700)
            config = root / "prometheus/prometheus.yml"
            config.write_text("global: {}")
            config.chmod(0o600)
            secret = root / "secrets/metrics-token"
            secret.write_text("never-rotate-this-token")
            secret.chmod(0o600)
            module.prepare(root)
            self.assertEqual(stat.S_IMODE(config.stat().st_mode), 0o644)
            self.assertEqual(stat.S_IMODE(config.parent.stat().st_mode), 0o755)
            self.assertEqual(stat.S_IMODE(secret.parent.stat().st_mode), 0o700)
            self.assertEqual(secret.read_text(), "never-rotate-this-token")
            outside = root / "outside"
            outside.write_text("untouched")
            (root / "grafana/escape").symlink_to(outside)
            with self.assertRaises(ValueError):
                module.prepare(root)
            self.assertEqual(outside.read_text(), "untouched")
