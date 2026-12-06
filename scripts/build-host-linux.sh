#!/usr/bin/env bash
set -euo pipefail

# Build AR Remote Desktop Host (CLI + native Neobrutalism GUI) on Linux
# (CachyOS / Arch / Hyprland Wayland / Ubuntu / Fedora).
# System deps (Arch/CachyOS): sudo pacman -S pipewire alsa-lib libxcb libxkbcommon mesa libdrm pkgconf
# System deps (Ubuntu/Debian): sudo apt install libpipewire-0.3-dev libasound2-dev libxcb1-dev libxkbcommon-dev libgbm-dev libdrm-dev libegl1-mesa-dev pkg-config

cd "$(dirname "$0")/.."
echo "Building ar-host & ar-host-ui (release) for Linux..."
cargo build --release -p ar-host -p ar-host-ui

echo "Built Linux Host binaries:"
ls -lh target/release/ar-host target/release/ar-host-ui
