#!/usr/bin/env bash
set -euo pipefail

# Package AR Remote Desktop for macOS into:
#   - .dmg (Drag-to-Applications disk image)
#   - .pkg (Standard macOS Installer package)
# for both Host (`AR Remote Desktop Host.app`) and macOS Client (`ar_client.app`).
#
# Usage: VERSION=0.1.0 ./scripts/package-macos.sh

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_VER="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -n 1)"
VERSION="${VERSION:-${DEFAULT_VER:-0.2.0}}"
ARCH="$(uname -m)"
DIST="$ROOT/dist"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$DIST"

HOST_APP="$ROOT/AR Remote Desktop Host.app"
if [ ! -d "$HOST_APP" ]; then
  "$ROOT/scripts/build-host-app.sh"
fi

package_app_bundle() {
  local APP_PATH="$1"
  local BASE_NAME="$2"
  local VOL_NAME="$3"
  local BUNDLE_ID="$4"

  local STAGE="$WORK/$BASE_NAME"
  mkdir -p "$STAGE"
  cp -R "$APP_PATH" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"

  local DMG_OUT="$DIST/${BASE_NAME}-${VERSION}-macos-${ARCH}.dmg"
  rm -f "$DMG_OUT"
  hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGE" \
    -ov \
    -format UDZO \
    "$DMG_OUT"

  local PKG_OUT="$DIST/${BASE_NAME}-${VERSION}-macos-${ARCH}.pkg"
  rm -f "$PKG_OUT"
  pkgbuild \
    --component "$APP_PATH" \
    --install-location /Applications \
    --identifier "$BUNDLE_ID" \
    --version "$VERSION" \
    "$PKG_OUT"
}

echo "Packaging macOS Host (.dmg + .pkg)..."
package_app_bundle \
  "$HOST_APP" \
  "AR-Remote-Host" \
  "AR Remote Desktop Host" \
  "com.arremote.host"

CLIENT_APP="$ROOT/apps/client/build/macos/Build/Products/Release/ar_client.app"
if [ -d "$CLIENT_APP" ]; then
  echo "Packaging macOS Desktop Client (.dmg + .pkg)..."
  # Present cleanly as AR Remote Desktop Client.app inside DMG/PKG
  CLIENT_RENAMED="$WORK/AR Remote Desktop Client.app"
  cp -R "$CLIENT_APP" "$CLIENT_RENAMED"
  package_app_bundle \
    "$CLIENT_RENAMED" \
    "AR-Remote-Client" \
    "AR Remote Desktop Client" \
    "com.arremote.arClient"
fi

echo "macOS packages ready in $DIST:"
ls -lh "$DIST"/*.dmg "$DIST"/*.pkg
