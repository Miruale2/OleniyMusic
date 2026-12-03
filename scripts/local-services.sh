#!/usr/bin/env bash
# Reconnect the already provisioned local cluster, without replacing user kubeconfig.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KUBE="$ROOT/.tools/containers/kubeconfig"
KUBECTL="$ROOT/.tools/kubectl"
case "${1:-status}" in
  status)
    "$KUBECTL" --kubeconfig "$KUBE" -n oleniy-music get pods,services
    systemctl --user --no-pager status oleniy-docker oleniy-api-forward oleniy-p2p-forward || true
    ;;
  forward)
    for unit in oleniy-api-forward oleniy-p2p-forward; do systemctl --user stop "$unit" 2>/dev/null || true; systemctl --user reset-failed "$unit" 2>/dev/null || true; done
    "$KUBECTL" --kubeconfig "$KUBE" -n oleniy-music set env deploy/p2p-seeder P2P_ADVERTISE_PORT=6881
    systemd-run --user --unit=oleniy-api-forward --property=Restart=always --property=RestartSec=3 \
      "$KUBECTL" --kubeconfig "$KUBE" -n oleniy-music port-forward --address 0.0.0.0 svc/gateway 8081:8080
    systemd-run --user --unit=oleniy-p2p-forward --property=Restart=always --property=RestartSec=3 \
      "$KUBECTL" --kubeconfig "$KUBE" -n oleniy-music port-forward --address 0.0.0.0 svc/p2p-seeder 8090:8000 6881:6881
    ;;
  publish)
    test $# -eq 2 || { echo 'Usage: local-services.sh publish /path/to/owned/audio.mp3'; exit 2; }
    python3 - "$2" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
if not p.is_file() or p.is_symlink() or p.suffix.lower() not in {'.mp3','.m4a','.ogg','.opus','.flac','.wav'}:
    raise SystemExit('Select a regular audio file')
if any(c in p.name for c in '/\\\r\n:'):
    raise SystemExit('Unsupported filename')
PY
    "$KUBECTL" --kubeconfig "$KUBE" -n oleniy-music exec deploy/ingest -- mkdir -p /media/public
    POD="$("$KUBECTL" --kubeconfig "$KUBE" -n oleniy-music get pod -l app=ingest -o jsonpath='{.items[0].metadata.name}')"
    "$KUBECTL" --kubeconfig "$KUBE" -n oleniy-music cp "$2" "$POD:/media/public/$(basename "$2")"
    "$KUBECTL" --kubeconfig "$KUBE" -n oleniy-music rollout restart deploy/p2p-seeder
    "$KUBECTL" --kubeconfig "$KUBE" -n oleniy-music rollout status deploy/p2p-seeder --timeout=60s
    ;;
  stop)
    systemctl --user stop oleniy-api-forward oleniy-p2p-forward
    echo 'Forwarding stopped; cluster and MySQL volume preserved.'
    ;;
  *) echo 'Usage: local-services.sh status|forward|publish FILE|stop'; exit 2 ;;
esac
