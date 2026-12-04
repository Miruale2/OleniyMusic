#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
for binary in docker kind kubectl; do command -v "$binary" >/dev/null || { echo "Нужен $binary" >&2; exit 1; }; done
python3 scripts/configure.py
if ! kind get clusters | grep -qx oleniy-music; then kind create cluster --name oleniy-music; fi
docker build -t oleniy-music-backend:go-postgres -f backend/Dockerfile .
kind load docker-image oleniy-music-backend:go-postgres --name oleniy-music
kubectl --context kind-oleniy-music create namespace oleniy-music --dry-run=client -o yaml | \
  kubectl --context kind-oleniy-music apply -f -
python3 scripts/configure.py --k8s | kubectl --context kind-oleniy-music apply -f -
kubectl --context kind-oleniy-music apply -k k8s/dev
kubectl --context kind-oleniy-music -n oleniy-music wait --for=condition=complete job/schema-init-postgres-v1 --timeout=300s
for app in auth catalog ingest stream worker importer gateway; do
  kubectl --context kind-oleniy-music -n oleniy-music rollout status deployment/"$app" --timeout=300s
done
echo "Готово. Для телефона: kubectl --context kind-oleniy-music -n oleniy-music port-forward --address 0.0.0.0 svc/gateway 8080:8080"
