#!/usr/bin/env bash
# Fail when any Go file under DIR (default: current directory) is not gofmt clean.
set -euo pipefail

dir=${1:-.}
unformatted=$(gofmt -l "$dir")
if [ -n "$unformatted" ]; then
  echo "These files need gofmt:" >&2
  echo "$unformatted" >&2
  exit 1
fi
echo "gofmt: clean"
