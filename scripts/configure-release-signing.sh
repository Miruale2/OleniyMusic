#!/usr/bin/env bash
# Upload the EXISTING signing key to GitHub Actions secrets, never to Git.
# Requires an authenticated GitHub CLI with repository administration access.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GH="${GH_BIN:-gh}"
REPO="${GH_REPO:-Miruale2/OleniyMusic}"
if [[ $# != 1 || "$1" != --legacy-local-key ]]; then
  echo "Usage: $0 --legacy-local-key" >&2
  echo "Preserves the signer used by the already distributed local APKs." >&2
  exit 2
fi
"$GH" auth status --hostname github.com
KEYSTORE="${OLENIY_KEYSTORE:-${XDG_CONFIG_HOME:-$HOME/.config}/.android/debug.keystore}"
if [[ ! -f "$KEYSTORE" && -f "$HOME/.android/debug.keystore" ]]; then
  KEYSTORE="$HOME/.android/debug.keystore"
fi
test -f "$KEYSTORE" || { echo "Set OLENIY_KEYSTORE to the existing local debug.keystore" >&2; exit 1; }
export OLENIY_STORE_PASSWORD=android
CERT="$(keytool -exportcert -keystore "$KEYSTORE" -alias androiddebugkey \
  -storepass:env OLENIY_STORE_PASSWORD | sha256sum | cut -d' ' -f1)"
EXPECTED=64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33
if [[ "$CERT" != "$EXPECTED" ]]; then
  echo "Refusing to configure a different signer from the distributed 1.3.4 APK." >&2
  exit 1
fi
base64 < "$KEYSTORE" | "$GH" secret set ANDROID_KEYSTORE_BASE64 --repo "$REPO"
printf '%s' "$OLENIY_STORE_PASSWORD" | "$GH" secret set ANDROID_STORE_PASSWORD --repo "$REPO"
printf '%s' androiddebugkey | "$GH" secret set ANDROID_KEY_ALIAS --repo "$REPO"
printf '%s' android | "$GH" secret set ANDROID_KEY_PASSWORD --repo "$REPO"
"$GH" variable set ANDROID_CERT_SHA256 --repo "$REPO" --body "$CERT"
echo "Configured persistent signing for $REPO. Private key was not added to Git."
