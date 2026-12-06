#!/usr/bin/env bash
set -euo pipefail

# Package iOS Client into an .ipa archive (for AltStore / Sideloadly / Xcode)
# Usage: VERSION=0.1.0 ./scripts/package-ios-ipa.sh

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_VER="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -n 1)"
VERSION="${VERSION:-${DEFAULT_VER:-0.2.0}}"
DIST="$ROOT/dist"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$DIST"

RUNNER="$ROOT/apps/client/build/ios/iphoneos/Runner.app"
if [ ! -d "$RUNNER" ]; then
  cd "$ROOT/apps/client"
  flutter build ios --release --no-codesign
fi

mkdir -p "$WORK/Payload"
cp -R "$RUNNER" "$WORK/Payload/Runner.app"
IPA_OUT="$DIST/AR-Remote-Client-${VERSION}-ios.ipa"
rm -f "$IPA_OUT"
(cd "$WORK" && zip -qry "$IPA_OUT" Payload)

echo "iOS IPA ready:"
ls -lh "$IPA_OUT"
