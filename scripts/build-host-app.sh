#!/bin/sh
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION="${VERSION:-$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -n 1)}"
VERSION="${VERSION:-0.2.0}"
APP="$ROOT/AR Remote Desktop Host.app"
BIN="$ROOT/target/release/ar-host-ui"

cd "$ROOT"
echo "Building ar-host-ui (release mode for full OpenH264 & Opus speed)..."
cargo build --release -p ar-host-ui

mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/ar-host-ui"
chmod +x "$APP/Contents/MacOS/ar-host-ui"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>ar-host-ui</string>
  <key>CFBundleIdentifier</key>
  <string>com.arremote.host</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>AR Remote Desktop Host</string>
  <key>CFBundleDisplayName</key>
  <string>AR Remote Desktop Host</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSScreenCaptureUsageDescription</key>
  <string>AR Remote Desktop Host captures your screen and system audio to stream over local Wi-Fi or USB.</string>
</dict>
</plist>
EOF

codesign --force --deep -s - "$APP" 2>/dev/null || true
echo "Built release app: $APP"
