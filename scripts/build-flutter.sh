#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FLUTTER_BIN="${FLUTTER_BIN:-flutter}"
PLATFORM="${1:-macos}"
if [[ $# -gt 0 ]]; then shift; fi
cd "$ROOT/flutter"
"$FLUTTER_BIN" pub get
"$FLUTTER_BIN" analyze --no-fatal-infos
"$FLUTTER_BIN" test
case "$PLATFORM" in
  android) "$FLUTTER_BIN" build apk --debug "$@" ;;
  ios) "$FLUTTER_BIN" build ios --simulator --debug "$@" ;;
  macos|windows|linux) "$FLUTTER_BIN" build "$PLATFORM" --release "$@" ;;
  *) echo 'Usage: build-flutter.sh android|ios|macos|windows|linux [Flutter build options]' >&2; exit 2 ;;
esac
