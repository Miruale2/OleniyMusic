#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
for binary in docker kind kubectl; do command -v "$binary" >/dev/null || { echo "Нужен $binary" >&2; exit 1; }; done
python3 scripts/configure.py
if ! kind get clusters | grep -qx oleniy-music; then kind create cluster --name oleniy-music --config k8s/local/kind.yaml; fi
docker build -t oleniy-penis-backend:0.2.0 -f backend/Dockerfile .
kind load docker-image oleniy-penis-backend:0.2.0 --name oleniy-music
for image in mysql:8.4 nginxinc/nginx-unprivileged:1.28-alpine; do
  docker pull "$image"
  kind load docker-image "$image" --name oleniy-music
done
kubectl --context kind-oleniy-music create namespace oleniy-music --dry-run=client -o yaml | \
  kubectl --context kind-oleniy-music apply -f -
python3 scripts/configure.py --k8s | kubectl --context kind-oleniy-music apply -f -
kubectl --context kind-oleniy-music apply -k k8s/dev
kubectl --context kind-oleniy-music -n oleniy-music wait --for=condition=complete job/schema-init-v2 --timeout=300s
kubectl --context kind-oleniy-music -n oleniy-music rollout status deployment/ingest --timeout=300s
kubectl --context kind-oleniy-music -n oleniy-music exec deploy/ingest -- mkdir -p /media/public
for app in auth catalog ingest stream worker importer gateway p2p-seeder; do
  kubectl --context kind-oleniy-music -n oleniy-music rollout status deployment/"$app" --timeout=300s
done
echo "Готово. Для телефона: kubectl --context kind-oleniy-music -n oleniy-music port-forward --address 0.0.0.0 svc/gateway 8080:8080"
echo "P2P: kubectl --context kind-oleniy-music -n oleniy-music port-forward --address 0.0.0.0 svc/p2p-seeder 8090:8000 6881:6881"
echo "Для port-forward: kubectl --context kind-oleniy-music -n oleniy-music set env deployment/p2p-seeder P2P_ADVERTISE_PORT=6881"
