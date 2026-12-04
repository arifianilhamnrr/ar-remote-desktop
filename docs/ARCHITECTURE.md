# AR Remote Desktop — Arsitektur Sistem & Spesifikasi Teknis

Dokumen ini menjelaskan arsitektur **Rust-First**, struktur workspace monorepo, protokol jaringan, pipeline media/input lintas platform, serta strategi khusus untuk **macOS Hackintosh (build awal)**, **Linux CachyOS + Hyprland**, dan **iOS (TikTok Live)**.

---

## 1. Prinsip Arsitektur

1. **Rust-First Engine:** Seluruh komponen berat (capture layar/audio, encoding, transportasi UDP/WebRTC, discovery mDNS, autentikasi, serialisasi protokol, injeksi input) ditulis di **Rust**.
2. **Ultra-Lightweight Host:** Aplikasi Host di laptop berjalan sebagai **daemon Rust native** (RAM target `15–35 MB`, CPU `< 5%` dengan HW encode) tanpa Electron atau Chromium.
3. **Single Cross-Platform Client UI:** Client untuk 5 platform (**iOS, Android, macOS, Linux, Windows**) menggunakan **Flutter** yang memanggil core Rust via **`flutter_rust_bridge` (v2)** untuk logika bisnis, pairing, dan protokol.
4. **Local-First & Zero-Cloud Dependency:** Seluruh komunikasi di Wi-Fi lokal atau kabel USB bekerja langsung *peer-to-peer* di LAN tanpa memerlukan server cloud/STUN eksternal.
5. **Graceful Hardware Fallback:** Pipeline capture dan encoder dirancang menggunakan trait Rust yang mampu melakukan *self-test* dan fallback otomatis (sangat krusial untuk AMD APU Hackintosh).

---

## 2. Diagram Arsitektur High-Level

```mermaid
flowchart LR
    subgraph Host ["Laptop Host (100% Rust Binary / Daemon)"]
        CAP["ar-capture\nmacOS SCK | Hyprland PipeWire | Win DXGI"]
        AUD["ar-capture (Audio)\nSCK Audio | PipeWire | WASAPI"]
        CODEC_V["ar-codec (Video)\nVT Probe / VA-API / NVENC -> SW Fallback"]
        CODEC_A["ar-codec (Audio)\nOpus 48kHz Stereo"]
        INP["ar-input\nCGEvent | libei / uinput | SendInput"]
        TRANS_H["ar-transport\nWebRTC + Local WS Signaling + mDNS"]
        AUTH["Pairing & Trust Store\nQR Token / PIN + TOFU Certs"]

        CAP --> CODEC_V --> TRANS_H
        AUD --> CODEC_A --> TRANS_H
        TRANS_H --> INP
        AUTH --- TRANS_H
    end

    subgraph Network ["Local Network (Wi-Fi 5GHz / USB Tethering)"]
        MDNS["mDNS (_ar-remote._tcp.local)"]
        WS["Local Signaling (TLS / WS)"]
        SRTP["DTLS-SRTP Media (UDP)\nH.264/HEVC + Opus"]
        DC["WebRTC DataChannels\nUnreliable: Mouse/Stats\nReliable: Keys/Control"]
    end

    subgraph Client ["Client App (Flutter + Rust FFI via flutter_rust_bridge)"]
        FFI["ar-client-ffi (Rust)\nDiscovery, Auth, Protocol, State"]
        RTC_C["Media Receiver\nHW Decode (VideoToolbox / MediaCodec)"]
        CAM["Native Camera Pipeline\nAVCaptureSession (iOS) / CameraX (Android)"]
        AMIX["Audio Session Controller\nAVAudioSession (.playAndRecord + .mixWithOthers)"]
        STAGE["Neobrutalism Stage Compositor\nGame Layer + Custom Facecam Clip + Safe-Area"]
        OUT["TikTok Live Broadcast\n(iOS ReplayKit / Android MediaProjection)"]

        FFI <--> RTC_C
        RTC_C --> STAGE
        RTC_C --> AMIX
        CAM --> STAGE
        STAGE --> OUT
        AMIX --> OUT
    end

    TRANS_H <--> MDNS <--> FFI
    TRANS_H <--> WS <--> FFI
    TRANS_H <--> SRTP <--> RTC_C
    TRANS_H <--> DC <--> FFI
```

---

## 3. Struktur Workspace Monorepo

```text
ar-remote-desktop/
├── Cargo.toml                      # Workspace root & shared dependency versions
├── PLAN.md                         # Master roadmap & aturan laporan fase
├── docs/                           # Dokumentasi modular (Architecture, Features, Design, Guidelines, Progress, Phases)
├── crates/
│   ├── ar-protocol/                # Tipe pesan (serde/bincode): Signaling, InputEvent, Telemetry, Config, Auth
│   ├── ar-capture/                 # Trait VideoCapturer & AudioCapturer + backend per OS
│   │   └── src/
│   │       ├── lib.rs              # Trait Frame, VideoCapturer, AudioCapturer, CaptureTarget
│   │       ├── macos/              # ScreenCaptureKit (Prioritas 1: Hackintosh)
│   │       ├── linux_wayland/      # ashpd ScreenCast portal + pipewire-rs (Prioritas 2: CachyOS Hyprland)
│   │       └── windows/            # DXGI Desktop Duplication + WASAPI Loopback (Fase 4)
│   ├── ar-codec/                   # Trait VideoEncoder, AudioEncoder + 1-frame HW probe & fallback
│   │   └── src/
│   │       ├── videotoolbox.rs     # macOS HW H.264/HEVC + probe guard Hackintosh
│   │       ├── vaapi.rs            # Linux AMD/Intel VA-API DMA-BUF encoder
│   │       ├── nvenc.rs            # NVIDIA NVENC (Linux/Windows)
│   │       ├── sw_h264.rs          # Low-latency SW fallback (x264 / OpenH264, thread-capped)
│   │       └── opus.rs             # Opus 48kHz stereo encoder (10-20ms frame)
│   ├── ar-input/                   # Trait InputInjector (mouse abs/rel, scroll, keycode, shortcuts)
│   │   └── src/
│   │       ├── macos.rs            # CGEventPost + AXIsProcessTrusted check
│   │       ├── linux_wayland.rs    # libei / RemoteDesktop portal + /dev/uinput fallback
│   │       └── windows.rs          # Win32 SendInput
│   ├── ar-transport/               # WebRTC peer engine, local HTTP/WS signaling, mDNS, QR payload, DTLS
│   ├── ar-host/                    # Binary daemon Host (CLI, config TOML, QR terminal, optional tray UI)
│   └── ar-client-ffi/              # API publik Rust untuk Flutter via flutter_rust_bridge v2
└── apps/
    └── client/                     # Flutter multi-platform app (iOS, Android, macOS, Linux, Windows)
        ├── lib/
        │   ├── theme/              # Neobrutalism tokens & reusable widgets
        │   ├── core/               # FFI bridge wrapper, state management, storage preset
        │   └── features/           # discovery/, stage/, facecam/, remote/, audio/, settings/
        └── ios/                    # Swift native bridge: AVAudioSession tuning & camera optimization
```

### Kontrak Trait Inti di Rust (`crates/`)
- **`VideoCapturer`**: Menghasilkan stream `VideoFrame` (mendukung `DmaBuf`, `CvPixelBuffer`, atau `RawShm` NV12/BGRA + timestamp PTS) tanpa melakukan copy memori yang tidak perlu.
- **`AudioCapturer`**: Menghasilkan `AudioChunk` PCM float32/i16 `48kHz` stereo per `10ms` atau `20ms` dari audio sistem (atau per-aplikasi di PipeWire).
- **`VideoEncoder`**: Menerima `VideoFrame`, mengeluarkan NAL unit terkompresi (`EncodedPacket` H.264/HEVC dengan metadata keyframe/SPS/PPS), mendukung `request_keyframe()` (PLI) dan `set_bitrate(kbps)` secara dinamis.
- **`InputInjector`**: Menerima `InputEvent` ter-normalisasi (`0.0..=1.0` untuk koordinat layar absolut, delta untuk mode touchpad, dan USB HID usage code untuk keyboard) lalu memetakannya ke API native masing-masing OS.

---

## 4. Deep-Dive Teknis Per Platform

### A. Host Prioritas 1: macOS (Hackintosh `x86_64` — AMD Radeon RX Vega 8)
Mesin target aktif saat ini menjalankan **macOS 26.7.1 (`x86_64`)** dengan **AMD Radeon RX Vega 8 (2 GB VRAM, Metal Supported — NootedRed)**.

1. **Video & System Audio Capture (`ScreenCaptureKit`)**:
   - Karena macOS >= 13, `ScreenCaptureKit` (`SCStream`) menangkap **layar sekaligus audio sistem** secara native dalam satu pipeline tanpa perlu driver virtual (seperti BlackHole).
   - Output pixel format diatur langsung ke **`kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` (`NV12`)** agar siap masuk ke encoder tanpa konversi warna BGRA→YUV di CPU.
   - Mendukung pemilihan sumber capture: *Full Display* atau *Specific Game Window* (agar notifikasi/chat lain di desktop tidak ikut terlihat di live).
2. **Encoding Strategy Khusus Hackintosh AMD APU**:
   - **Realita Hardware:** Di Hackintosh dengan AMD APU (Vega 8 + NootedRed), *VideoToolbox hardware H.264/HEVC encoding* sering kali gagal atau tidak didukung kext meskipun Metal rendering aktif.
   - **Solusi Arsitektural (`EncoderProbe`):**
     1. Saat `ar-host` menyala, lakukan uji encode 1 frame dummy via `VideoToolbox` (`EnableLowLatencyRateControl = true`, `RealTime = true`, `RequireHardwareAcceleratedVideoEncoder = true`).
     2. Jika berhasil dalam `< 100ms` dan menghasilkan NAL valid → gunakan **`HW VideoToolbox`**.
     3. Jika gagal/error → otomatis fallback ke **`SW Low-Latency H.264`** (`x264` / `OpenH264`) dengan profil khusus laptop hemat CPU:
        - Default resolusi `720p @ 30fps` atau `720p @ 60fps` (konfigurabel)
        - Preset `ultrafast`, tune `zerolatency`, `sliced-threads`, `intra-refresh`
        - Pembatasan jumlah thread encoder (`max_threads = min(4, cpu_cores / 2)`) agar core CPU utama tetap lega untuk game.
     4. Status encoder aktif selalu dikirim via telemetry dan ditampilkan sebagai badge di UI Client (`ENC: VT-HW` vs `ENC: SW-FAST`).
3. **Input Injection (`CoreGraphics`)**:
   - Menggunakan `CGEventCreateMouseEvent`, `CGEventCreateScrollWheelEvent`, `CGEventCreateKeyboardEvent`, dan `CGEventPost`.
   - Wajib memeriksa `CGPreflightScreenCaptureAccess()` dan `AXIsProcessTrusted()` saat startup serta memberi pesan jelas di terminal/UI jika izin macOS belum diberikan.

### B. Host Prioritas 2: Linux CachyOS + Hyprland (Wayland)
Di dual-boot **CachyOS + Hyprland** pada hardware yang sama (`AMD Radeon RX Vega 8`), performa hardware encoding justru jauh lebih optimal karena driver open-source Linux (`amdgpu` + Mesa `VA-API`) mendukung akselerasi VCN/VCE secara native:

1. **Screen Capture (`xdg-desktop-portal-hyprland` + `PipeWire`)**:
   - Meminta sesi `ScreenCast` lewat `ashpd` (D-Bus) dengan `PersistMode::ExplicitlyRevoked` + simpan `restore_token` di config lokal agar tidak muncul dialog pemilihan monitor setiap kali reconnect.
   - Menerima buffer via `pipewire-rs`, memprioritaskan **DMA-BUF zero-copy** (dengan fallback SHM jika modifier GPU tidak cocok).
2. **Audio Capture (`PipeWire`)**:
   - Menghubungkan stream `pipewire-rs` ke monitor sink default atau menargetkan node aplikasi game spesifik (*per-app audio isolation*).
3. **Hardware Video Encoding (`VA-API` / `NVENC`)**:
   - Jalur utama AMD/Intel Linux: **VA-API** (menerima surface NV12/DMA-BUF langsung di GPU Vega 8 → beban CPU bisa `< 3%`!).
   - Jalur NVIDIA Linux: **NVENC**.
   - Fallback: SW low-latency H.264 yang sama dengan macOS.
4. **Input Injection (`Wayland`)**:
   - Jalur utama: `xdg-desktop-portal` **RemoteDesktop** + **`libei` (`reis`)**.
   - Jalur fallback stabil untuk Hyprland: **`/dev/uinput`** (`evdev` crate, memakai udev rule + grup `input` tanpa perlu menjalankan daemon sebagai `root`).

### C. Client Utama: iOS (iPhone — TikTok Live Companion)
1. **Hardware Decoding:** Stream H.264/HEVC dari host di-decode via hardware **VideoToolbox** di iPhone melalui pipeline WebRTC (`flutter_webrtc` / native `RTCVideoView` Metal texture) untuk menjaga baterai dan temperatur.
2. **Facecam Pipeline (`AVCaptureSession`):**
   - Resolusi capture kamera dibatasi ke **`720p @ 30fps`** (sudah sangat tajam untuk kotak/lingkaran facecam, menghemat panas dan RAM).
   - Dirender ke Flutter `Texture` (GPU zero-copy `CVPixelBuffer`) agar bisa di-clip dengan `CustomClipper` Neobrutalism di 60fps tanpa stutter.
3. **Audio Session untuk ReplayKit (TikTok Live):**
   - Native Swift mengatur `AVAudioSession`:
     - Category: `.playAndRecord`
     - Mode: `.default` (bukan `.voiceChat` agar tidak mengecilkan/memono-kan audio game ke earpiece!)
     - Options: `[.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]`
   - Terpasang listener `AVAudioSession.interruptionNotification` dan `routeChangeNotification` agar audio otomatis pulih jika ReplayKit mulai/berhenti atau Bluetooth tersambung.
4. **USB Low-Latency Path (Fase 3):**
   - Mendeteksi interface jaringan lokal dari **iPhone USB Tethering** (`enX` / `ipheth` / `usbmuxd`) dan memprioritaskan ICE candidate interface USB dibandingkan Wi-Fi bila keduanya aktif.

### D. Ekspansi Platform (Fase 4): Windows & Android
- **Windows Host:** `DXGI Desktop Duplication` (`windows-capture`), `WASAPI Loopback`, HW encoder `NVENC` / `MediaFoundation` (`QSV`/`AMF`), dan input via `SendInput`.
- **Android Client:** `MediaCodec` hardware decode, `CameraX` preview texture, `AudioManager` mixing, serta dukungan Android Screen Broadcast / TikTok Live Mobile Gaming.
- **Desktop Client (macOS/Linux/Windows):** Memakai codebase Flutter yang sama dengan penambahan keyboard capture penuh, scroll presisi, dan multi-monitor switcher.

---

## 5. Protokol Jaringan, Signaling & Pairing

```mermaid
sequenceDiagram
    participant Host as Host Daemon (Rust)
    participant LAN as Wi-Fi 5GHz / USB LAN
    participant Client as Client App (iOS/Multi-Platform)

    Host->>LAN: mDNS Advertise (_ar-remote._tcp.local, os, host_id, port)
    Host->>Host: Generate Ephemeral Pairing Token (QR + 6-digit PIN)
    Client->>LAN: Browse mDNS / Scan QR Code
    Client->>Host: WSS /pair (PIN/Token + Client PubKey)
    Host-->>Client: Paired! (Host Cert Fingerprint + Session JWT/Token)
    Client->>Host: WSS /signal (Request Offer + Preferred Codec/FPS)
    Host-->>Client: SDP Offer (H.264 + Opus + DataChannels)
    Client-->>Host: SDP Answer + Local Host ICE Candidates
    Note over Host,Client: Direct Encrypted LAN UDP Session (DTLS-SRTP)
    Host->>Client: Video RTP + Audio RTP
    Client->>Host: DC-Unreliable (MouseMove) & DC-Reliable (Key/Click/Quality)
    Host->>Client: DC-Unreliable (Telemetry: FPS, RTT, Bitrate, CPU%, EncoderMode)
```

### Struktur Payload QR Pairing
Format URI ringkas agar cepat dipindai kamera iPhone:
```text
arremote://pair?v=1&ip=192.168.1.15&port=7878&id=<host_uuid>&tok=<ephemeral_token>&fp=<sha256_cert_prefix>
```
- Mendukung daftar multi-IP jika laptop punya Wi-Fi dan kabel USB sekaligus.
- Token pairing bersifat sementara (expire dalam 5 menit atau setelah sekali pakai).

### Pembagian WebRTC DataChannel
| Channel | Mode | Payload Utama |
| :--- | :--- | :--- |
| `ctrl-reliable` | Ordered, Reliable | Klik mouse, keydown/keyup, shortcut OS, ganti monitor, ubah bitrate/resolusi, audio mute, disconnect |
| `input-fast` | Unordered, MaxRetransmits=0 | Pergerakan mouse kontinu (60–120Hz), wheel delta |
| `telemetry` | Unordered, MaxRetransmits=0 | Stats host tiap 500ms: FPS capture, FPS encode, encode time (ms), bitrate (kbps), CPU%, mode encoder (`HW`/`SW`) |

---

## 6. Target & Anggaran Performa (Performance Budget)

| Komponen | Target MVP (Hackintosh SW Fallback) | Target Optimal (HW Encode: VA-API / VT) |
| :--- | :--- | :--- |
| **Resolusi & FPS Default** | `720p @ 30fps` / `720p @ 60fps` | `720p @ 60fps` / `1080p @ 60fps` |
| **Bitrate Video LAN** | `3 – 6 Mbps` (adaptif) | `6 – 14 Mbps` (adaptif) |
| **Audio** | Opus 48kHz Stereo, `96 kbps`, 20ms | Opus 48kHz Stereo, `128 kbps`, 10ms |
| **End-to-End Latency** | `< 55 ms` (Wi-Fi 5GHz) | `< 30 ms` (Wi-Fi 5GHz) / `< 18 ms` (USB) |
| **Host RAM Footprint** | `< 45 MB` | `< 35 MB` |
| **Host CPU Overhead** | `< 15–20%` (thread-capped SW) | `< 5%` (HW Encode) |
| **iPhone Thermal & Battery** | Stabil > 60 menit tanpa throttling parah (cam 720p30 + 0-blur UI) | Stabil > 90 menit |
