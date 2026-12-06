#!/usr/bin/env bash
set -euo pipefail

# Package AR Remote Desktop Android Client (.apk) into dist/
# Usage: VERSION=0.1.0 ./scripts/package-android.sh [--all-abis]

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_VER="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -n 1)"
VERSION="${VERSION:-${DEFAULT_VER:-0.2.0}}"
DIST="$ROOT/dist"
mkdir -p "$DIST"

cd "$ROOT/apps/client"
if [ "${1:-}" = "--all-abis" ]; then
  flutter build apk --release --split-per-abi
  for abi in arm64-v8a armeabi-v7a x86_64; do
    SRC="build/app/outputs/flutter-apk/app-${abi}-release.apk"
    if [ -f "$SRC" ]; then
      cp "$SRC" "$DIST/AR-Remote-Client-${VERSION}-android-${abi}.apk"
    fi
  done
else
  APK="build/app/outputs/flutter-apk/app-release.apk"
  if [ ! -f "$APK" ]; then
    flutter build apk --release --target-platform android-arm64
  fi
  cp "$APK" "$DIST/AR-Remote-Client-${VERSION}-android-arm64.apk"
fi

echo "Android APK ready in $DIST:"
ls -lh "$DIST"/*.apk
