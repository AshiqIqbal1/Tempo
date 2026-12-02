#!/usr/bin/env bash
# Fail when a Docker image is larger than a limit.
# Usage: check-image-size.sh IMAGE MAX_MB   (MB = 1,000,000 bytes, as Docker prints it)
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 IMAGE MAX_MB" >&2
  exit 2
fi
image=$1
max_mb=$2
case "$max_mb" in
  '' | *[!0-9]*) echo "MAX_MB must be a whole number, got '$max_mb'" >&2; exit 2 ;;
esac

size=$(docker image inspect --format '{{.Size}}' "$image")
case "$size" in
  '' | *[!0-9]*) echo "could not read the size of image '$image'" >&2; exit 2 ;;
esac

limit=$((max_mb * 1000000))
mb=$((size / 1000000))
if [ "$size" -gt "$limit" ]; then
  echo "FAIL: $image is ${mb} MB, above the ${max_mb} MB limit" >&2
  exit 1
fi
echo "OK: $image is ${mb} MB, within the ${max_mb} MB limit"
