#!/usr/bin/env bash
# Free runner disk space by removing large toolchains these jobs never use.
# Keeps the Android SDK and Java, which the Flutter APK build needs.
set -euo pipefail

df -h / | tail -1
sudo rm -rf /usr/share/dotnet /opt/ghc /usr/local/.ghcup /opt/hostedtoolcache/CodeQL /usr/local/share/boost
sudo docker image prune --all --force >/dev/null 2>&1 || true
df -h / | tail -1
