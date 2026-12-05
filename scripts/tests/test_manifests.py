from pathlib import Path
import xml.etree.ElementTree as ET
import yaml

ROOT = Path(__file__).resolve().parents[2]


def test_kubernetes_resources():
    resources = []
    for file in (ROOT / "k8s/base").glob("*.yaml"):
        if file.name != "kustomization.yaml":
            resources.extend(yaml.safe_load_all(file.read_text()))
    deployments = {item["metadata"]["name"]: item for item in resources if item["kind"] == "Deployment"}
    assert set(deployments) == {"auth", "catalog", "ingest", "stream", "worker", "importer", "gateway"}
    for item in deployments.values():
        pod = item["spec"]["template"]["spec"]
        assert pod["securityContext"]["runAsNonRoot"]
        for container in pod["containers"]:
            assert container["resources"]["limits"]
            assert container["securityContext"]["allowPrivilegeEscalation"] is False
    assert any(item["kind"] == "StatefulSet" and item["metadata"]["name"] == "postgres" for item in resources)
    assert any(item["kind"] == "Job" for item in resources)
    assert any(item["kind"] == "NetworkPolicy" for item in resources)


def test_compose_architecture_and_private_database():
    compose = yaml.safe_load((ROOT / "compose.yaml").read_text())
    assert set(compose["services"]) == {"postgres", "init", "auth", "catalog", "ingest", "worker", "importer", "stream", "gateway"}
    assert "ports" not in compose["services"]["postgres"]
    assert compose["networks"]["private"]["internal"] is True
    assert compose["services"]["postgres"]["image"].startswith("postgres:17-alpine")


def test_android_name_and_foreground_player():
    namespace = "{http://schemas.android.com/apk/res/android}"
    manifest = ET.parse(ROOT / "android/app/src/main/AndroidManifest.xml").getroot()
    app = manifest.find("application")
    service = app.find("service")
    assert service.get(namespace+"foregroundServiceType") == "mediaPlayback"
    assert service.get(namespace+"exported") == "false"
    assert app.get(namespace+"allowBackup") == "false"
    strings = ET.parse(ROOT / "android/app/src/main/res/values/strings.xml").getroot()
    assert strings.find("string").text == "Олений Пенис"
    assert len(list((ROOT / "android/app/src/main/assets").glob("*.opus"))) == 3


def test_android_transparent_navigation_keeps_controls_inside_safe_area():
    activity = (ROOT / "android/app/src/main/java/dev/oleniy/music/MainActivity.kt").read_text()
    ui = (ROOT / "android/app/src/main/java/dev/oleniy/music/ui/MusicApp.kt").read_text()
    styles = ET.parse(ROOT / "android/app/src/main/res/values/strings.xml").getroot()
    values = {item.attrib["name"]: item.text for item in styles.find("style").findall("item")}
    assert values["android:navigationBarColor"] == "@android:color/transparent"
    assert "navigationBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT)" in activity
    assert "window.isNavigationBarContrastEnforced = false" in activity
    assert "Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q" in activity
    assert "WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom)" in ui
    assert "tonalElevation = 0.dp" in ui


def test_go_service_commands():
    compose = yaml.safe_load((ROOT / "compose.yaml").read_text())
    for name in ["auth", "catalog", "ingest", "stream", "worker", "importer"]:
        assert compose["services"][name]["command"] == ["oleniy", name]
    assert compose["services"]["init"]["command"] == ["oleniy", "migrate"]
    assert compose["x-backend"]["healthcheck"]["test"] == ["CMD", "oleniy", "healthcheck"]
    assert "FROM golang:" in (ROOT / "backend/Dockerfile").read_text()


def test_isolated_vps_profile_has_no_bot_mounts_or_public_api():
    compose = yaml.safe_load((ROOT / "deploy/production/compose.yaml").read_text())
    assert compose["name"] == "oleniy"
    assert "ports" not in compose["services"]["database"]
    assert "ports" not in compose["services"]["api"]
    assert compose["services"]["edge"]["ports"] == ["${OLENIY_HTTP_BIND:-127.0.0.1:18080}:80"]
    assert compose["networks"]["music"]["internal"] is True
    assert compose["services"]["database"]["pull_policy"] == "never"
    for service in compose["services"].values():
        assert service["mem_limit"]
        assert 0 < service["cpus"] <= 0.25
        assert service["pids_limit"] == 64
        assert service.get("privileged") is not True
        assert service.get("network_mode") != "host"
        for mount in service.get("volumes", []):
            assert "ctf_bot" not in mount
            assert "docker.sock" not in mount
    mounts = compose["services"]["auth"]["volumes"] if "auth" in compose["services"] else compose["services"]["api"]["volumes"]
    assert "music:/media" in mounts


def test_public_vps_override_only_changes_edge():
    class ComposeLoader(yaml.SafeLoader):
        pass

    ComposeLoader.add_constructor(
        "!override", lambda loader, node: loader.construct_sequence(node)
    )
    override = yaml.load(
        (ROOT / "deploy/production/compose.public.yaml").read_text(),
        Loader=ComposeLoader,
    )
    assert set(override["services"]) == {"edge"}
    edge = override["services"]["edge"]
    assert edge["ports"] == ["80:80", "443:443"]
    assert edge["environment"]["OLENIY_SITE_ADDRESS"] == "music.oleny.fun"
    caddy = (ROOT / "deploy/production/Caddyfile").read_text()
    assert "admin off" in caddy
    assert "header_up X-Real-IP {remote_host}" in caddy


if __name__ == "__main__":
    tests = [value for name, value in list(globals().items()) if name.startswith("test_")]
    for test in tests:
        test()
    print(f"{len(tests)} manifest/client checks passed")
