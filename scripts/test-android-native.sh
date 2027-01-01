#!/usr/bin/env bash
# Run only against an explicitly selected local/emulated device, never a VPS.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEVICE="${1:-emulator-5554}"
FLUTTER_BIN="${FLUTTER_BIN:-flutter}"
ADB="${ADB:-${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}/platform-tools/adb}"
LOG="${OLENIY_ANDROID_TEST_LOGS:-$ROOT/dist/android-native}"
MODE="${2:-full}"
case "$MODE" in
  release)
    targets=(integration_test/release_smoke_test.dart)
    apk="$ROOT/flutter/build/app/outputs/flutter-apk/app-debug.apk"
    [[ -s "$apk" ]] || { echo "Missing prebuilt smoke APK" >&2; exit 1; }
    options=(--use-application-binary="$apk")
    limit=240
    ;;
  full)
    targets=(integration_test/android_player_test.dart integration_test/native_playback_test.dart)
    options=()
    limit=1200
    ;;
  *) echo "Expected release or full" >&2; exit 2 ;;
esac
# GNU timeout on Linux or coreutils gtimeout on macOS.
timer=timeout
command -v timeout >/dev/null || timer=gtimeout
adb_cmd() { "$timer" -k 3s 12s "$ADB" -s "$DEVICE" "$@"; }
mkdir -p "$LOG"
collect() {
  code=$?
  trap - EXIT
  adb_cmd logcat -d -t 1500 -v threadtime > "$LOG/logcat.txt" 2>&1 || true
  adb_cmd shell dumpsys activity exit-info dev.oleniy.music > "$LOG/exit-info.txt" 2>&1 || true
  exit "$code"
}
trap collect EXIT
adb_cmd logcat -c
cd "$ROOT/flutter"
# Use the official integrationDriver: Flutter 3.50's `test --no-dds` tries
# to subscribe to a DDS-only golden comparator stream, even without goldens.
# A failing driver/test still fails the job. No filtering/ignoring failures.
for target in "${targets[@]}"; do
  # A fresh test process owns one AudioService handler. Never reuse an engine
  # from the previous target. This is scoped to the explicit test device.
  adb_cmd shell am force-stop dev.oleniy.music
  "$timer" -k 10s "${limit}s" "$FLUTTER_BIN" drive --no-pub "${options[@]}" --target="$target" \
    --driver=test_driver/integration_test.dart -d "$DEVICE" --no-dds \
    --no-keep-app-running 2>&1 | tee -a "$LOG/flutter-test.txt"
done
