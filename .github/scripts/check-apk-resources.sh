#!/usr/bin/env bash
# Fail when a built APK is missing a resource that the app only looks up by name.
# Release builds shrink resources, and a resource referenced only by a string at
# runtime (such as the notification small icon) is silently dropped.
# Usage: check-apk-resources.sh APK TYPE/NAME...   (for example drawable/ic_stat_tempo)
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 APK TYPE/NAME..." >&2
  exit 2
fi
apk=$1
shift
[ -f "$apk" ] || { echo "APK not found: $apk" >&2; exit 2; }

aapt2=$(command -v aapt2 || true)
if [ -z "$aapt2" ]; then
  sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
  [ -n "$sdk" ] && aapt2=$(ls "$sdk"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1 || true)
fi
[ -n "$aapt2" ] || { echo "aapt2 not found (put it on PATH or set ANDROID_HOME)" >&2; exit 2; }

table=$("$aapt2" dump resources "$apk")
[ -n "$table" ] || { echo "aapt2 reported no resources for $apk" >&2; exit 2; }

missing=0
for res in "$@"; do
  if grep -Eq "^[[:space:]]*resource 0x[0-9a-f]+ ${res}\$" <<<"$table"; then
    echo "OK: $apk contains $res"
  else
    echo "FAIL: $apk is missing $res" >&2
    missing=1
  fi
done
exit "$missing"
