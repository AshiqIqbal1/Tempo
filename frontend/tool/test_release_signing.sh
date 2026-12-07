#!/usr/bin/env bash
# Verifies Android release signing end to end with real `flutter build apk`.
#
# Scenarios:
#   1. no key.properties            -> build fails with a clear message
#   2. key.properties, missing file -> build fails naming the keystore path
#   3. key.properties incomplete    -> build fails naming the missing keys
#   4. TEMPO_ALLOW_DEBUG_SIGNING=true, no key.properties -> builds, debug signer, warns
#   5. valid key.properties         -> builds, signed with the test keystore
#
# Uses a throwaway keystore in a temp directory. Any existing
# android/key.properties is moved aside and restored on exit, and the
# test-signed app-release.apk is deleted so it cannot be installed by mistake.
# Usage: frontend/tool/test_release_signing.sh   (needs flutter, keytool, apksigner)
set -uo pipefail
unset TEMPO_ALLOW_DEBUG_SIGNING

FRONTEND="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEYPROPS="$FRONTEND/android/key.properties"
TMP="$(mktemp -d)"
APK="$FRONTEND/build/app/outputs/flutter-apk/app-release.apk"
FAILED=0

ANDROID_SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
APKSIGNER="$(command -v apksigner || ls "$ANDROID_SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)"
[ -n "$APKSIGNER" ] || { echo "apksigner not found (set ANDROID_HOME)"; exit 2; }

if [ -e "$KEYPROPS" ]; then mv "$KEYPROPS" "$TMP/key.properties.orig"; fi
cleanup() {
  rm -f "$KEYPROPS" "$APK"
  if [ -e "$TMP/key.properties.orig" ]; then mv "$TMP/key.properties.orig" "$KEYPROPS"; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

build() { (cd "$FRONTEND" && flutter build apk --release --target-platform android-arm64 2>&1); }
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILED=1; }

expect_failure() { # name, expected substring
  local out; rm -f "$APK"; out="$(build)"; local rc=$?
  if [ $rc -ne 0 ] && grep -qF -- "$2" <<<"$out" && [ ! -e "$APK" ]; then pass "$1"
  else fail "$1 (rc=$rc, wanted message: $2)"; echo "$out" | tail -15; fi
}

signer_sha256() { "$APKSIGNER" verify --print-certs "$APK" | sed -n 's/.*certificate SHA-256 digest: //p' | head -1; }

keytool -genkeypair -keystore "$TMP/test.jks" -storetype JKS -alias testkey \
  -keyalg RSA -keysize 2048 -validity 2 -storepass testpass123 -keypass testpass123 \
  -dname "CN=Tempo Test, O=Test" >/dev/null 2>&1 || { echo "keytool failed"; exit 2; }
TEST_SHA="$(keytool -list -v -keystore "$TMP/test.jks" -storepass testpass123 2>/dev/null \
  | sed -n 's/.*SHA256: //p' | tr -d ':' | tr 'A-F' 'a-f' | head -1)"

# 1. No key.properties
expect_failure "1. no key.properties fails clearly" "key.properties"

# 2. key.properties points at a missing keystore
cat > "$KEYPROPS" <<PROPS
storePassword=testpass123
keyPassword=testpass123
keyAlias=testkey
storeFile=$TMP/does-not-exist.jks
PROPS
expect_failure "2. missing keystore file fails clearly" "does-not-exist.jks"

# 3. key.properties missing required keys
printf 'storeFile=%s\n' "$TMP/test.jks" > "$KEYPROPS"
expect_failure "3. incomplete key.properties fails clearly" "keyAlias"

# 4. Explicit CI opt-in, no key.properties
rm -f "$KEYPROPS" "$APK"
out="$(TEMPO_ALLOW_DEBUG_SIGNING=true build)"; rc=$?
if [ $rc -eq 0 ] && [ -e "$APK" ] && "$APKSIGNER" verify --print-certs "$APK" | grep -q 'CN=Android Debug' \
  && grep -qF 'signed with the DEBUG key' <<<"$out"; then
  pass "4. opt-in builds with the debug key and warns"
else fail "4. opt-in build (rc=$rc)"; echo "$out" | tail -15; fi

# 5. Valid key.properties
cat > "$KEYPROPS" <<PROPS
storePassword=testpass123
keyPassword=testpass123
keyAlias=testkey
storeFile=$TMP/test.jks
PROPS
rm -f "$APK"; out="$(build)"; rc=$?
if [ $rc -eq 0 ] && [ -e "$APK" ] && [ "$(signer_sha256)" = "$TEST_SHA" ]; then
  pass "5. release APK is signed with the key.properties keystore"
  "$APKSIGNER" verify --print-certs "$APK" | grep -E 'Signer #1 certificate (DN|SHA-256)'
else fail "5. signed build (rc=$rc, signer=$(signer_sha256), want=$TEST_SHA)"; echo "$out" | tail -15; fi

exit $FAILED
