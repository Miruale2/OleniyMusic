#!/usr/bin/env bash
# Fast, offline Flutter checks shared by every release job.
set -euo pipefail
cd "$(dirname "$0")/../flutter"
exec "${FLUTTER_BIN:-flutter}" test --no-pub --reporter expanded \
  test/widget_test.dart test/mobile_player_test.dart test/native_controls_test.dart \
  test/fast_switch_test.dart test/commit_offline_test.dart test/app_updates_test.dart \
  test/persistent_session_test.dart test/private_history_test.dart test/social_test.dart
