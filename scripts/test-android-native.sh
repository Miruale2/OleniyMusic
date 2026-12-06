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
# Use the official integrationDriver: Flutter 3.50's `test --no-dds` tries
# to subscribe to a DDS-only golden comparator stream, even without goldens.
# A failing driver/test still fails the job. No filtering/ignoring failures.
for target in integration_test/android_player_test.dart integration_test/native_playback_test.dart; do
  # A fresh test process owns one AudioService handler. Never reuse an engine
  # from the previous target. This is scoped to the explicit test device.
  "$ADB" -s "$DEVICE" shell am force-stop dev.oleniy.music
  "$FLUTTER_BIN" drive --target="$target" \
    --driver=test_driver/integration_test.dart -d "$DEVICE" --no-dds \
    --no-keep-app-running 2>&1 | tee -a "$LOG/flutter-test.txt"
done
