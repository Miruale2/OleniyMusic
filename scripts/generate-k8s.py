#!/usr/bin/env python3
"""Render repetitive Kubernetes Deployment/Service manifests from a small spec."""
from pathlib import Path
import yaml

root = Path(__file__).resolve().parents[1]
documents = []
security = {
    "allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True,
    "capabilities": {"drop": ["ALL"]},
}
for name in ["auth", "catalog", "ingest", "stream", "worker", "importer"]:
    worker = name in ["worker", "importer"]
    container = {
        "name": name, "image": "oleniy-penis-backend:0.2.0", "imagePullPolicy": "IfNotPresent",
        "command": ["python", "-m", f"music.{name}"] if worker else
                   ["uvicorn", f"music.{name}:app", "--host", "0.0.0.0", "--port", "8000", "--no-access-log"],
        "env": [
            {"name": "DATABASE_URL", "valueFrom": {"secretKeyRef": {"name": "music-secrets", "key": "DATABASE_URL"}}},
            {"name": "MEDIA_ROOT", "value": "/media"},
        ],
        "securityContext": security,
        "resources": {
            "requests": {"cpu": "200m" if worker else "100m", "memory": "256Mi" if worker else "128Mi"},
            "limits": {"cpu": "2" if worker else "1", "memory": "1Gi" if worker else "384Mi"},
        },
        "volumeMounts": [{"name": "tmp", "mountPath": "/tmp"}],
    }
    volumes = [{"name": "tmp", "emptyDir": {}}]
    if name in ["ingest", "stream", "worker", "importer"]:
        container["volumeMounts"].append({"name": "media", "mountPath": "/media", "readOnly": name == "stream"})
        volumes.append({"name": "media", "persistentVolumeClaim": {"claimName": "music-media"}})
    if name in ["ingest", "importer"]:
        container["env"].append({"name": "IMPORT_KEY", "valueFrom": {
            "secretKeyRef": {"name": "music-secrets", "key": "IMPORT_KEY"}}})
    if not worker:
        container["ports"] = [{"name": "http", "containerPort": 8000}]
        container["readinessProbe"] = {"httpGet": {"path": "/health/ready", "port": "http"}, "periodSeconds": 5}
        container["livenessProbe"] = {"httpGet": {"path": "/health/live", "port": "http"},
                                      "initialDelaySeconds": 15, "periodSeconds": 15}
        documents.append({
            "apiVersion": "v1", "kind": "Service", "metadata": {"name": name},
            "spec": {"selector": {"app": name}, "ports": [{"name": "http", "port": 8000, "targetPort": "http"}]},
        })
    documents.append({
        "apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": name},
        "spec": {"replicas": 1, "selector": {"matchLabels": {"app": name}},
                 "template": {"metadata": {"labels": {"app": name}},
                              "spec": {"securityContext": {
                                  "runAsNonRoot": True, "runAsUser": 10001, "runAsGroup": 10001, "fsGroup": 10001,
                                  "seccompProfile": {"type": "RuntimeDefault"}},
                                  "terminationGracePeriodSeconds": 6000 if worker else 30,
                                  "containers": [container], "volumes": volumes}}},
    })

documents.extend([
    {"apiVersion": "v1", "kind": "Service", "metadata": {"name": "gateway"},
     "spec": {"selector": {"app": "gateway"}, "ports": [{"name": "http", "port": 8080, "targetPort": "http"}]}},
    {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": "gateway"},
     "spec": {"replicas": 1, "selector": {"matchLabels": {"app": "gateway"}},
              "template": {"metadata": {"labels": {"app": "gateway"}},
                           "spec": {
                               "securityContext": {"runAsNonRoot": True, "runAsUser": 101, "runAsGroup": 101,
                                                   "fsGroup": 101, "seccompProfile": {"type": "RuntimeDefault"}},
                               "containers": [{
                                   "name": "gateway", "image": "nginxinc/nginx-unprivileged:1.28-alpine",
                                   "ports": [{"name": "http", "containerPort": 8080}],
                                   "securityContext": security,
                                   "resources": {"requests": {"cpu": "50m", "memory": "32Mi"},
                                                 "limits": {"cpu": "500m", "memory": "128Mi"}},
                                   "volumeMounts": [
                                       {"name": "config", "mountPath": "/etc/nginx/conf.d/default.conf",
                                        "subPath": "default.conf", "readOnly": True},
                                       {"name": "tmp", "mountPath": "/tmp"},
                                   ],
                                   "readinessProbe": {"httpGet": {"path": "/health/live", "port": "http"}},
                                   "livenessProbe": {"httpGet": {"path": "/health/live", "port": "http"}},
                               }],
                               "volumes": [
                                   {"name": "config", "configMap": {"name": "gateway-config"}},
                                   {"name": "tmp", "emptyDir": {}},
                               ],
                           }}}},
])
destination = root / "k8s/base/services.yaml"
destination.write_text("# Generated by scripts/generate-k8s.py\n" +
                       yaml.safe_dump_all(documents, sort_keys=False), encoding="utf-8")
print(destination)
