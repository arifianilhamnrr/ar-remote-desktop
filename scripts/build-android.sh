#!/usr/bin/env bash
set -euo pipefail

# Build AR Remote Desktop Client Android APK (ARM64 release)
cd "$(dirname "$0")/../apps/client"
flutter build apk --release --target-platform android-arm64
ls -lh build/app/outputs/flutter-apk/app-release.apk
