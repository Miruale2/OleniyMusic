#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHED="$HOME/tmp/accessibility-lab/.toolchain"
if [[ -z "${JAVA_HOME:-}" && -x "$CACHED/jdk-21/bin/java" ]]; then export JAVA_HOME="$CACHED/jdk-21"; fi
if [[ -z "${ANDROID_HOME:-}" && -d "$CACHED/android-sdk" ]]; then export ANDROID_HOME="$CACHED/android-sdk"; fi
if [[ -z "${ANDROID_HOME:-}" ]]; then
  echo "Укажите ANDROID_HOME (SDK с android-36) и JAVA_HOME (JDK 21)." >&2; exit 1
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
printf 'sdk.dir=%s\n' "$ANDROID_HOME" > "$ROOT/android/local.properties"
if [[ -d "$CACHED/gradle-home" ]]; then
  export GRADLE_USER_HOME="${GRADLE_USER_HOME:-$CACHED/gradle-home}"
fi
GRADLE="$ROOT/android/gradlew"
if [[ -x "$ROOT/.tools/gradle-8.13/bin/gradle" ]]; then GRADLE="$ROOT/.tools/gradle-8.13/bin/gradle"; fi
if [[ ! -f "$ROOT/android/app/src/main/assets/aurora.opus" ]]; then python3 "$ROOT/scripts/generate-demo.py"; fi
"$GRADLE" -p "$ROOT/android" --no-daemon :app:assembleDebug :app:lintDebug :app:testDebugUnitTest "$@"
mkdir -p "$ROOT/dist"
cp "$ROOT/android/app/build/outputs/apk/debug/app-debug.apk" "$ROOT/dist/oleniy-penis-mvp.apk"
TOOLS="$ANDROID_HOME/build-tools/35.0.0"
"$TOOLS/apksigner" verify --verbose "$ROOT/dist/oleniy-penis-mvp.apk"
"$TOOLS/aapt" dump badging "$ROOT/dist/oleniy-penis-mvp.apk" | sed -n '1,8p'
(cd "$ROOT/dist" && sha256sum oleniy-penis-mvp.apk | tee oleniy-penis-mvp.apk.sha256)
