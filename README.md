# AR Remote Desktop

> **Ultra-low latency, Rust-first local Wi-Fi screen mirroring & remote desktop** with a **Neobrutalism** multi-platform Flutter client, customizable Facecam Studio, on-device AI Background Removal, and Live Chat overlay — designed for **macOS, Linux, Windows, iOS, and Android**.

---

## Highlights

- **Rust-First Host (`AR // HOST`):** Zero-Electron native Rust daemon + `egui` Neobrutalism GUI (`~12 MB`), hardware-accelerated **VideoToolbox H.264 (`~4.2 ms/frame`)** on macOS, tuned **OpenH264** low-latency fallback, **pure-Rust Opus 48 kHz stereo** system audio, WebRTC DTLS-SRTP encryption, LAN mDNS auto-discovery, and **auto-refreshing QR Code + 6-digit PIN**.
- **Host-Side Zoom & Smooth Follow-Cursor (`Ctrl +` / `Ctrl -` / `Ctrl 0`):** Pre-encode hardware crop-zoom (`1.0×` – `4.0×`) that automatically follows your laptop cursor smoothly so small desktop UI/text stays razor-sharp on compact phone screens — controllable via global laptop hotkeys (`Ctrl +`, `Ctrl -`, `Ctrl 0`, `Ctrl+Opt/Alt+F`), Host GUI, or directly from the phone (`SCREEN -> HOST ZOOM`).
- **USB Wired Low-Latency Mode & Live High Bitrate (`2.5–20 Mbps`, `720p/1080p` @ `60 FPS`):** Zero-playout-delay WebRTC (`0 ms` jitter hold), decoupled A/V streams, live bitrate switching without reconnecting (Host GUI & phone), plus automatic **USB cable routing** (`iPhone Personal Hotspot USB`, `Android USB Tethering`, macOS `USB-NCM`, `AUTO` or `⚡ USB ONLY`).
- **5-Platform Capture & Clients:**
  - **Host:** macOS (`ScreenCaptureKit`), Linux Wayland/PipeWire + X11 (`xcap` + `cpal`), Windows (`DXGI` + `WASAPI Loopback`).
  - **Client:** iOS, Android, macOS, Linux, Windows (Flutter + `flutter_rust_bridge` v2 + `flutter_webrtc`).
- **Facecam & Broadcast Studio (Mobile & Desktop):**
  - Default **CAM OFF** on connect, 6 Neobrutalism shapes, rear LED Flash + brightness, **on-device AI Remove Background** (Apple Vision Neural Engine on iOS / Google ML Kit on Android: transparent `CUTOUT` + solid Chroma/Neobrutalism backdrops).
  - **Split-Screen Layouts** (`FLOATING`, `GAME ATAS`, `CAM ATAS` + adjustable split ratio), **independent Screen & Webcam Zoom/Pan/Rotation (`0°/90°/180°/270°`)**, and **Device Orientation Lock**.
  - **Audio Mixer** with ReplayKit-safe 48 kHz iOS `AVAudioSession`, **real-time Mic VU Meter**, and persistent **Studio Presets**.
  - **Live Chat Overlay via Link:** Native reader for **YouTube Live** & **Twitch**, plus native transparent **WebView** overlay (`WKWebView` / Android `WebView`) for **TikFinity (TikTok Live)** / StreamElements / Streamlabs chat widgets.

---

## Download Packages (GitHub Releases)

Ready-to-install packages are published automatically on [GitHub Releases](https://github.com/arifianilhamnrr/ar-remote-desktop/releases):

| Platform | Component | Package Formats |
| :--- | :--- | :--- |
| **Linux** (Ubuntu / Debian / CachyOS / Arch / Hyprland) | Host & Client | `.deb`, `.AppImage`, `.tar.gz`, Arch/CachyOS [`PKGBUILD`](packaging/linux/PKGBUILD) |
| **macOS** (Intel `x86_64` & Apple Silicon `arm64`) | Host & Client | `.dmg`, `.pkg` |
| **Windows** (`x64`) | Host & Client | `.exe` installer (Inno Setup), `.zip` portable |
| **Android** (`arm64-v8a`) | Client | `.apk` |
| **iOS** | Client | `.ipa` (AltStore / Sideloadly / Xcode) |

---

## Building, Packaging & Versioning (SemVer)

```bash
# Run all tests
cargo test --workspace
cd apps/client && flutter analyze && flutter test && cd ../..

# Package macOS (.dmg + .pkg)
./scripts/package-macos.sh

# Package Linux (.deb + .AppImage + .tar.gz) — run on Linux
./scripts/package-linux.sh

# Package Arch Linux / CachyOS native package
cd packaging/linux && makepkg -si

# Package Android (.apk)
./scripts/package-android.sh

# Package iOS (.ipa)
./scripts/package-ios-ipa.sh

# Bump Semantic Version (MAJOR.MINOR.PATCH) & trigger automatic GitHub Release
./scripts/bump-version.sh minor   # or: patch / major / 0.3.0
git add -A && git commit -m "chore(release): bump to vX.Y.Z"
git tag vX.Y.Z && git push origin main --tags
```

```powershell
# Package Windows (.exe installer + .zip) — run on Windows
.\scripts\package-windows.ps1
```

---

## Documentation

- [PLAN.md](PLAN.md) — Master plan & phase roadmap
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Rust-first system architecture & protocol
- [docs/FEATURES.md](docs/FEATURES.md) — Complete feature catalog (`F-01` – `F-34`)
- [docs/DESIGN.md](docs/DESIGN.md) — Neobrutalism Design System tokens & stage spec
- [docs/GUIDELINES.md](docs/GUIDELINES.md) — Technical constraints & security standards
- [docs/PROGRESS.md](docs/PROGRESS.md) — Live progress tracker & changelog
