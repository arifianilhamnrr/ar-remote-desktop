#!/usr/bin/env bash
set -euo pipefail

# Package AR Remote Desktop for Linux into:
#   - .deb (Debian / Ubuntu / Pop!_OS / Mint)
#   - .AppImage (Universal Linux: CachyOS / Arch / Hyprland / Fedora / Ubuntu)
#   - .tar.gz (Portable binaries)
#
# Usage: VERSION=0.1.0 ./scripts/package-linux.sh

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_VER="$(sed -n 's/^version = "\([^"]*\)"/\1/p' "$ROOT/Cargo.toml" | head -n 1)"
VERSION="${VERSION:-${DEFAULT_VER:-0.2.0}}"
ARCH_UNAME="$(uname -m)"
case "$ARCH_UNAME" in
  x86_64)  DEB_ARCH="amd64"; APPIMAGE_ARCH="x86_64" ;;
  aarch64) DEB_ARCH="arm64"; APPIMAGE_ARCH="aarch64" ;;
  *)       DEB_ARCH="$ARCH_UNAME"; APPIMAGE_ARCH="$ARCH_UNAME" ;;
esac

DIST="$ROOT/dist"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$DIST"

cd "$ROOT"

# 1. Build Rust Host binaries if not already built
if [ ! -x "$ROOT/target/release/ar-host-ui" ] || [ ! -x "$ROOT/target/release/ar-host" ]; then
  echo "Building ar-host & ar-host-ui (release)..."
  cargo build --release -p ar-host -p ar-host-ui
fi

# 2. Portable .tar.gz (Host)
HOST_TAR_DIR="$WORK/ar-remote-host-${VERSION}-linux-${APPIMAGE_ARCH}"
mkdir -p "$HOST_TAR_DIR"
cp "$ROOT/target/release/ar-host" "$ROOT/target/release/ar-host-ui" "$HOST_TAR_DIR/"
cp "$ROOT/packaging/linux/ar-remote-host.desktop" "$ROOT/packaging/linux/ar-remote.svg" "$HOST_TAR_DIR/"
tar -C "$WORK" -czf "$DIST/ar-remote-host-${VERSION}-linux-${APPIMAGE_ARCH}.tar.gz" "$(basename "$HOST_TAR_DIR")"

# 3. Debian .deb package (Host)
if command -v dpkg-deb >/dev/null 2>&1; then
  DEB_ROOT="$WORK/deb-host"
  mkdir -p "$DEB_ROOT/DEBIAN" \
           "$DEB_ROOT/usr/bin" \
           "$DEB_ROOT/usr/share/applications" \
           "$DEB_ROOT/usr/share/icons/hicolor/scalable/apps"
  install -m 755 "$ROOT/target/release/ar-host" "$DEB_ROOT/usr/bin/ar-host"
  install -m 755 "$ROOT/target/release/ar-host-ui" "$DEB_ROOT/usr/bin/ar-host-ui"
  install -m 644 "$ROOT/packaging/linux/ar-remote-host.desktop" "$DEB_ROOT/usr/share/applications/ar-remote-host.desktop"
  install -m 644 "$ROOT/packaging/linux/ar-remote.svg" "$DEB_ROOT/usr/share/icons/hicolor/scalable/apps/ar-remote.svg"
  cat > "$DEB_ROOT/DEBIAN/control" <<EOF
Package: ar-remote-host
Version: ${VERSION}
Section: utils
Priority: optional
Architecture: ${DEB_ARCH}
Depends: libc6, libasound2 | libasound2t64, libxcb1, libxkbcommon0, libgbm1, libegl1
Recommends: pipewire, xdg-desktop-portal
Maintainer: Arifian Ilham <arifianilhamnur@gmail.com>
Homepage: https://github.com/arifianilhamnrr/ar-remote-desktop
Description: Ultra-low latency Rust local screen mirroring & remote desktop host
 Streams desktop screen (Wayland PipeWire / X11) and system audio over local
 Wi-Fi via WebRTC (H.264 + Opus) with a native Neobrutalism companion GUI.
EOF
  dpkg-deb --build --root-owner-group "$DEB_ROOT" "$DIST/ar-remote-host_${VERSION}_${DEB_ARCH}.deb"
fi

# 4. Universal Linux .AppImage (Host)
APPIMAGE_TOOL=""
if command -v appimagetool >/dev/null 2>&1; then
  APPIMAGE_TOOL="$(command -v appimagetool)"
elif [ -x "$WORK/appimagetool" ]; then
  APPIMAGE_TOOL="$WORK/appimagetool"
else
  echo "Downloading appimagetool for ${APPIMAGE_ARCH}..."
  if curl -fsSL -o "$WORK/appimagetool" \
    "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-${APPIMAGE_ARCH}.AppImage"; then
    chmod +x "$WORK/appimagetool"
    APPIMAGE_TOOL="$WORK/appimagetool"
  fi
fi

if [ -n "$APPIMAGE_TOOL" ]; then
  APPDIR="$WORK/AR-Remote-Host.AppDir"
  mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/share/icons/hicolor/scalable/apps"
  install -m 755 "$ROOT/target/release/ar-host" "$APPDIR/usr/bin/ar-host"
  install -m 755 "$ROOT/target/release/ar-host-ui" "$APPDIR/usr/bin/ar-host-ui"
  install -m 644 "$ROOT/packaging/linux/ar-remote-host.desktop" "$APPDIR/ar-remote-host.desktop"
  install -m 644 "$ROOT/packaging/linux/ar-remote.png" "$APPDIR/ar-remote.png"
  install -m 644 "$ROOT/packaging/linux/ar-remote.svg" "$APPDIR/usr/share/icons/hicolor/scalable/apps/ar-remote.svg"
  ln -sf ar-remote.png "$APPDIR/.DirIcon"
  cat > "$APPDIR/AppRun" <<'EOF'
#!/usr/bin/env bash
HERE="$(dirname "$(readlink -f "$0")")"
export PATH="$HERE/usr/bin:$PATH"
if [ "${1:-}" = "--cli" ]; then
  shift
  exec "$HERE/usr/bin/ar-host" "$@"
fi
exec "$HERE/usr/bin/ar-host-ui" "$@"
EOF
  chmod +x "$APPDIR/AppRun"
  ARCH="$APPIMAGE_ARCH" "$APPIMAGE_TOOL" --appimage-extract-and-run \
    "$APPDIR" "$DIST/AR-Remote-Host-${VERSION}-${APPIMAGE_ARCH}.AppImage"
fi

# 5. Optional Linux Flutter Client bundle (.deb, .AppImage, .tar.gz)
CLIENT_BUNDLE="$ROOT/apps/client/build/linux/x64/release/bundle"
if [ "$APPIMAGE_ARCH" = "aarch64" ]; then
  CLIENT_BUNDLE="$ROOT/apps/client/build/linux/arm64/release/bundle"
fi

if [ -d "$CLIENT_BUNDLE" ] && [ -x "$CLIENT_BUNDLE/ar_client" ]; then
  echo "Packaging Linux Flutter Client..."
  tar -C "$CLIENT_BUNDLE" -czf "$DIST/ar-remote-client-${VERSION}-linux-${APPIMAGE_ARCH}.tar.gz" .

  if command -v dpkg-deb >/dev/null 2>&1; then
    DEB_CLI="$WORK/deb-client"
    mkdir -p "$DEB_CLI/DEBIAN" \
             "$DEB_CLI/opt/ar-remote-client" \
             "$DEB_CLI/usr/bin" \
             "$DEB_CLI/usr/share/applications" \
             "$DEB_CLI/usr/share/icons/hicolor/scalable/apps"
    cp -a "$CLIENT_BUNDLE/." "$DEB_CLI/opt/ar-remote-client/"
    ln -sf /opt/ar-remote-client/ar_client "$DEB_CLI/usr/bin/ar_client"
    install -m 644 "$ROOT/packaging/linux/ar-remote-client.desktop" "$DEB_CLI/usr/share/applications/ar-remote-client.desktop"
    install -m 644 "$ROOT/packaging/linux/ar-remote.svg" "$DEB_CLI/usr/share/icons/hicolor/scalable/apps/ar-remote.svg"
    cat > "$DEB_CLI/DEBIAN/control" <<EOF
Package: ar-remote-client
Version: ${VERSION}
Section: utils
Priority: optional
Architecture: ${DEB_ARCH}
Depends: libc6, libgtk-3-0 | libgtk-3-0t64, libgl1
Maintainer: Arifian Ilham <arifianilhamnur@gmail.com>
Homepage: https://github.com/arifianilhamnrr/ar-remote-desktop
Description: AR Remote Desktop Client (Neobrutalism Receiver & Facecam Studio)
 Multi-platform Flutter + Rust client for receiving local low-latency screen
 mirroring streams with customizable Neobrutalism Facecam & Live Chat overlays.
EOF
    dpkg-deb --build --root-owner-group "$DEB_CLI" "$DIST/ar-remote-client_${VERSION}_${DEB_ARCH}.deb"
  fi

  if [ -n "$APPIMAGE_TOOL" ]; then
    CLI_DIR="$WORK/AR-Remote-Client.AppDir"
    mkdir -p "$CLI_DIR/usr/bin" "$CLI_DIR/usr/share/icons/hicolor/scalable/apps"
    cp -a "$CLIENT_BUNDLE/." "$CLI_DIR/usr/bin/"
    install -m 644 "$ROOT/packaging/linux/ar-remote-client.desktop" "$CLI_DIR/ar-remote-client.desktop"
    install -m 644 "$ROOT/packaging/linux/ar-remote.png" "$CLI_DIR/ar-remote.png"
    install -m 644 "$ROOT/packaging/linux/ar-remote.svg" "$CLI_DIR/usr/share/icons/hicolor/scalable/apps/ar-remote.svg"
    ln -sf ar-remote.png "$CLI_DIR/.DirIcon"
    cat > "$CLI_DIR/AppRun" <<'EOF'
#!/usr/bin/env bash
HERE="$(dirname "$(readlink -f "$0")")"
export LD_LIBRARY_PATH="$HERE/usr/bin/lib:${LD_LIBRARY_PATH:-}"
exec "$HERE/usr/bin/ar_client" "$@"
EOF
    chmod +x "$CLI_DIR/AppRun"
    ARCH="$APPIMAGE_ARCH" "$APPIMAGE_TOOL" --appimage-extract-and-run \
      "$CLI_DIR" "$DIST/AR-Remote-Client-${VERSION}-${APPIMAGE_ARCH}.AppImage"
  fi
fi

echo "Linux packages ready in $DIST:"
ls -lh "$DIST"
