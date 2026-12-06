#!/usr/bin/env bash
# Run only against an explicitly selected local/emulated device, never a VPS.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEVICE="${1:-emulator-5554}"
FLUTTER_BIN="${FLUTTER_BIN:-flutter}"
ADB="${ADB:-${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}/platform-tools/adb}"
LOG="${OLENIY_ANDROID_TEST_LOGS:-$ROOT/dist/android-native}"
mkdir -p "$LOG"
collect() {
  code=$?
  trap - EXIT
  "$ADB" -s "$DEVICE" logcat -d -v threadtime > "$LOG/logcat.txt" 2>&1 || true
  "$ADB" -s "$DEVICE" shell dumpsys activity exit-info dev.oleniy.music > "$LOG/exit-info.txt" 2>&1 || true
  exit "$code"
}
trap collect EXIT
"$ADB" -s "$DEVICE" logcat -c
cd "$ROOT/flutter"
# DDS is not required by integration_test and was unreliable on hosted runners.
# Keep the true exit code. Do not turn a crashed app into a passing CI job.
"$FLUTTER_BIN" test integration_test/android_player_test.dart \
  -d "$DEVICE" --no-dds --reporter expanded 2>&1 | tee "$LOG/flutter-test.txt"
