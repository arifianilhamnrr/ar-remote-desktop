# Laporan Penyelesaian — Fase 1: MVP Mirroring & Facecam Studio (macOS Hackintosh → iOS)

> Status: **BUILD, AUDIT & DEPLOY SELESAI — MENUNGGU VALIDASI LIVE STREAMING OLEH USER**.  
> Seluruh komponen engineering Fase 1 (Video H.264 + Audio Opus + WebRTC Host-Offerer + Auth LAN + Facecam iPhone Nyata + Audio ReplayKit + Neobrutalism UI di Host & iOS) sudah terpasang, lolos seluruh test otomatis, dan ter-deploy ke Mac (`AR Remote Desktop Host.app` `--release`) & iPhone SE fisik (`com.arremote.arClient`).

---

## 1. Metadata Fase
- **Fase:** `Fase 1`
- **Tanggal Mulai:** `2026-12-04`
- **Tanggal Selesai (Engineering & Deploy):** `2026-12-04`
- **Status:** `SELESAI DENGAN CATATAN (Menunggu Uji Live Fisik User di Hackintosh → iPhone → TikTok)`
- **Lingkungan Pengujian:**
  - **Host:** macOS `26.7.1` (`25G241`, `x86_64` Hackintosh) — `AMD Radeon RX Vega 8` (2 GB VRAM, Metal Supported)
  - **Client:** iPhone SE (`iPhone12,8`, "Ar", `com.arremote.arClient`, iOS signed Profile build `53.5 MB`)
  - **Jaringan:** Wi-Fi lokal (`en0: 192.168.0.101`, mDNS `_ar-remote._tcp.local.`)

---

## 2. Ringkasan Eksekutif
Seluruh pipeline MVP **macOS Hackintosh → iOS** selesai dibangun ulang dan seluruh bug fatal dari percobaan sebelumnya telah diperbaiki. Host kini menjadi **WebRTC Offerer** sesuai [docs/ARCHITECTURE.md](../ARCHITECTURE.md) dengan stream **H.264 video + Opus 48kHz stereo system audio + 3 DataChannels** terenkripsi DTLS-SRTP dan signaling terautentikasi token (`/signal?token=...`). Aplikasi iOS kini menampilkan **kamera iPhone nyata (`720p @ 30fps`)** di dalam 6 bentuk bingkai **Neobrutalism** dengan kontrol switch Depan/Belakang, Mirror Flip, tag `● LIVE`, `AVAudioSession` khusus TikTok ReplayKit, Wakelock, Clean Feed Mode, serta alur 1-step **Scan QR → langsung Pair & Mirror**.

---

## 3. Fitur & Deliverable yang Selesai
- [x] `F-01` & `F-03B` — **macOS Screen & Audio Capture (`ScreenCaptureKit`) + Host Zoom & Smooth Follow-Cursor**: Fix FourCC NV12 (`from_be_bytes`), batas `minimumFrameInterval`, strip GPU row-stride padding (NV12 & non-planar BGRA), kursor aktif, konversi audio `CMBlockBuffer` non-interleaved stereo → interleaved Float32 48kHz PCM, plus **Host-side pre-encode Zoom (`1.0×`–`4.0×` via `SCStreamConfiguration.sourceRect`) & smooth Follow-Cursor** yang dikontrol dari shortcut global laptop (`Ctrl +` / `Ctrl -` / `Ctrl 0` / `Ctrl+Opt/Alt+F`), Host GUI, maupun HP (`SCREEN -> HOST ZOOM`).
- [x] `F-02` — **Encoder H.264 & Opus Audio**: OpenH264 (BSD) dengan periodic IDR (tiap 2 detik) + `force_keyframe` instan saat client connect + validasi buffer; pure-Rust RFC 6716 **Opus stereo encoder (`opus1`, BSD-3-Clause, 20ms @ 48kHz)**; build `--release` menurunkan encode IDR 720p dari ~63 ms ke **34 ms**.
- [x] `F-09` & `F-10` — **mDNS Auto-Discovery & 1-Step QR + 6-Digit PIN Pairing (Auto-Refresh)**: Ranking IPv4 LAN privat di mDNS & Host, endpoint `POST /pair/qr` dan `POST /pair`, plus **rotasi QR & PIN otomatis** saat expired/terpakai (`ar_host::run_with_controls`) + countdown real-time & tombol manual `↻ NEW QR / PIN` di `ar-host-ui`.
- [x] `F-15`, `F-16`, `F-17`, `F-18`, `F-20`, `F-22`, `F-22B` — **Facecam Studio, Remove Background (AI), Split-Screen, Rotasi, Live Chat & Presets**: Kamera default **OFF**, `FacecamController` (`<=720p @ 30fps`, `audio: false`), **Remove Background on-device (`SegmentedCameraController` Apple Vision Neural Engine + Metal `FlutterTexture`: `CUTOUT` transparan / `GREEN` / `DARK` / `PAPER` / `YELLOW` / `MINT`)**, 3 mode layout kanvas (`FLOATING`, `GAME ATAS`, `CAM ATAS`) + rasio split + rotasi `0°/90°/180°/270°` + kunci orientasi HP, **Live Chat Overlay (`CHAT`: YouTube Live & Twitch native + transparent iOS `WKWebView` untuk TikFinity TikTok Chat Widget / StreamElements)**, Flash LED, dan **Studio Presets persisten**.
- [x] `F-19` & `F-27` — **Clean Feed Mode & Default `STREAM LOCK`**: Menyembunyikan 100% HUD, telemetry, dan Safe-Area Guide (exit lewat 3-finger tap atau long-press sudut kanan atas).
- [x] `F-24` & `F-25` — **ReplayKit-Safe 48kHz Audio Session, Audio Mixer & Real-Time Mic VU Meter**: Native Swift `AVAudioSession` (`48 kHz`, `10 ms` IO buffer, `.playAndRecord`, `.default`, `.mixWithOthers`, `.defaultToSpeaker`, `.allowBluetoothA2DP`, auto-recovery interruption) + `Helper.setAppleAudioConfiguration`, slider volume & mute Game Audio, slider **iPhone Mic Gain (`setInputGain`)** dengan deteksi jujur `isInputGainSettable`, serta **Real-Time Mic Level / VU Meter (`MicLevelMonitor` via `AVAudioEngine` + `BrutalLevelMeter` 18-segmen + dB)** yang otomatis berhenti saat Audio Mixer ditutup.
- [x] `F-31`, `F-32`, `F-33` — **Telemetry Real-Time, Host GUI Neobrutalism & Keamanan LAN**: Badge FPS/RTT/Mbps/CPU/Encoder live dari Host, `ar-host-ui` bergaya Neobrutalism dengan QR/PIN tersinkronisasi + tombol `■ STOP / KILL SWITCH` + peringatan izin Screen Recording, serta autentikasi wajib token di WS `/signal` (tolak `401`).

---

## 4. Perubahan Struktur & File Utama
| Path | Deskripsi Perubahan |
| :--- | :--- |
| `crates/ar-capture/src/macos.rs` | Fix NV12 endianness, row-stride stripping (NV12 & BGRA non-planar), `minimumFrameInterval`, safe `CMBlockBuffer::copy_data_bytes` + de-planarizing stereo audio + `AudioCaptureHandle`. |
| `crates/ar-codec/src/opus_enc.rs`, `sw_h264.rs` | Tambah `OpusAudioEncoder` (`opus1` 48kHz stereo 20ms) + periodic IDR & buffer bounds check pada OpenH264. |
| `crates/ar-protocol/src/signaling.rs` | Ubah `SignalingMessage::Control { command }` agar valid untuk semua varian serde JSON + tambah test kontrak JSON Flutter↔Rust. |
| `crates/ar-transport/src/webrtc_transport.rs`, `signaling.rs`, `mdns.rs`, `pairing_client.rs` | Host-Offerer WebRTC (H.264 + Opus + 3 DataChannels, negotiated payload types via `get_parameters()`, LAN UDP bind, trickle ICE, `wait_connected`), auth `/signal?token=...` (401), `POST /pair/qr`, IPv4 LAN ranking. |
| `crates/ar-host/src/lib.rs`, `crates/ar-host-ui/src/main.rs`, `scripts/build-host-app.sh` | `run_with_bundle` berbagi QR/PIN yang sama + shutdown Kill-Switch + dedicated Opus audio task + idle CPU saver + Neobrutalism GUI + build `--release`. |
| `crates/ar-client-ffi/src/api.rs` + generated FRB | Tambah FFI `pair_with_qr` & `pair_with_pin`. |
| `apps/client/ios/Runner/AppDelegate.swift`, `Info.plist` | Native `AVAudioSession` ReplayKit (`48 kHz`) + interruption recovery + `MicLevelMonitor` (`AVAudioEngine` real-time VU meter) + `setMicGain` + `setCameraTorch` + Bonjour discovery (`NetServiceBrowser`) + Wakelock channel. |
| `apps/client/lib/core/webrtc_client.dart`, `ios_system_bridge.dart`, `theme/brutal_widgets.dart`, `features/facecam/*`, `features/stage/*`, `features/discovery/*` | WebRTC Answerer + live telemetry/RTT + `FacecamController` kamera `720p30` nyata + `BrutalLevelMeter` + half-height `SCREEN` & `CAM STUDIO` slider controls + persistent `StudioPresetStore` + 1-step QR Discovery Neobrutalism. |

---

## 5. Bukti Pengujian & Metrik Performa Nyata

### A. Hasil Test Otomatis & Build
- `cargo test --workspace`: **PASS — 55 test, 0 warning**.
- `flutter analyze`: **PASS — No issues found**.
- `flutter test`: **PASS — 11/11 test lolos** (termasuk `chat_test.dart`, `preset_test.dart`, `theme_test.dart`, `bridge_test.dart`).
- Build release Host macOS (`./scripts/build-host-app.sh`): **BERHASIL** → `AR Remote Desktop Host.app` (**12 MB** native Rust, disalin ke `~/Applications`).
- Build & Deploy iOS (`flutter build ios --profile` + `xcrun devicectl`): **BERHASIL** → `Runner.app` (**54.1 MB**) ter-install di iPhone SE (`com.arremote.arClient`).
- Build release Android (`./scripts/build-android.sh`): **BERHASIL** → `app-release.apk` (**102.2 MB**, ARM64 + Rust FFI + ML Kit AI Remove BG + NSD + WebView).
- Build release macOS Desktop Client (`flutter build macos --release`): **BERHASIL** → `ar_client.app` (**118.7 MB**).

### B. Benchmark Performa Nyata
| Metrik | Target | Hasil Terukur | Status |
| :--- | :--- | :--- | :---: |
| **Hardware VideoToolbox 720p NV12 (`--release`, `vt_probe`)** | `< 15 ms` | **`4.17 ms/frame` (~240 max FPS, `ENC: VT-HW`, `MaxFrameDelayCount=0`)** | ✅ |
| **OpenH264-Low 720p NV12 Fallback (`--release`, `vt_probe`)** | `< 35 ms` | **`9.79 ms/frame` (~102 max FPS, `ENC: SW-FAST`)** | ✅ |
| **Opus 48kHz Stereo 10ms (`opus1` unit test)** | `10 ms frame` | **PASS** (1024-sample CoreAudio chunk → 2×10ms Opus) | ✅ |
| **WebRTC H.264 + Opus + DC E2E (`webrtc_e2e`)** | `< 3s handshake` | **`0.62 s`** (connected + A/V + DataChannel) | ✅ |
| **Ukuran Binary Host Native** | Ringan (0 Electron) | **`9.4 MB` CLI / `12 MB` GUI `.app`** | ✅ |
| **Uji Live In-Game (FPS, Latency, CPU, Suhu iPhone, TikTok ReplayKit)** | `720p30+, <55ms, Audio Jernih` | *Menunggu hasil tes fisik langsung dari user* | 🟡 |

---

## 6. Kendala yang Ditemui & Solusi
| # | Kendala / Bug (dari Implementasi Sebelumnya) | Akar Masalah | Solusi yang Diterapkan |
| :-: | :--- | :--- | :--- |
| 1 | Pairing via `AR Remote Desktop Host.app` selalu `401 Unauthorized` | GUI membuat `PairingBundle` #1 untuk QR, lalu `ar_host::run()` membuat `PairingBundle` #2 acak | Ekstrak `ar_host::run_with_bundle(config, bundle, shutdown_rx, status_tx)` agar GUI & server memakai 1 bundle identik. |
| 2 | `unsupported codec type by this transceiver` & layar hitam | Alur Offer/Answer terbalik, RTP PT di-hardcode `102`, ICE tidak di-gather/trickle, tidak ada IDR saat connect | Balik jadi **Host = Offerer** (sesuai `ARCHITECTURE.md`), baca PT hasil negosiasi dari `RtpSender::get_parameters()`, bind IPv4 LAN eksplisit, trickle ICE, dan force IDR saat peer connect + periodic IDR 2 detik. |
| 3 | `ScreenCaptureKit` error 1003 NV12 + buffer/audio salah | Typo `u32::from_le_bytes(*b"420v")`, menyalin `bytes_per_row` dengan padding, non-planar BGRA `planes==0`, audio `CMBlockBuffer` non-interleaved dibaca linear | Perbaiki ke `from_be_bytes`, strip padding per baris (planar & non-planar), set `minimumFrameInterval`, salin audio via `copy_data_bytes` + interleave L/R. |
| 4 | Encode lambat (~16 fps @ 63 ms) | `build-host-app.sh` membangun `target/debug` tanpa optimasi | Ubah ke `cargo build --release` (`opt-level = 3`, thin LTO) → IDR turun ke `34 ms`. |
| 5 | Kamera iPhone masih placeholder & audio sistem 0% | `FacecamFrame` hanya ikon, belum ada Opus encoder/track, `AppDelegate.swift` kosong | Tambah `FacecamController` (`720p30`, `audio: false`), `OpusAudioEncoder` (`opus1`), WebRTC audio track, `AVAudioSession` ReplayKit di `AppDelegate.swift` + `Helper.setAppleAudioConfiguration`. |
| 6 | WS `/signal` terbuka tanpa autentikasi | Tidak ada validasi token pada endpoint `/signal` | Wajib `?token=<session_token>` tervalidasi (tolak `401` sebelum upgrade WS) + endpoint `/pair/qr`. |
| 7 | `Positioned` di dalam `RepaintBoundary` gagal di Flutter | `Positioned` harus direct child `Stack` | Pindahkan `RepaintBoundary` ke dalam `Positioned`. |
| 8 | Viewfinder `SCAN PAIR QR` di iPhone dan ke-3 card `AR // HOST` di Mac tertutup kotak hitam solid | `BoxDecoration` transparan dengan `boxShadow` di Flutter mengisi area dalam kotak hitam; `Order::Background` di `egui` menimpa `CentralPanel` | Hapus `boxShadow` dari viewfinder transparan; ganti `brutal_card` ke `egui::Frame::shadow` + vector QR `paint_qr` + `ScrollArea` + tombol 1-klik izin Screen Recording. |
| 9 | File tertimpa antar-sesi & belum ada version control | Repo belum pakai git | Inisialisasi local git (`main`, commit `28df855`) dengan `.gitignore` anti-artifact/rahasia. |
| 10 | QR Pairing hang/gagal & Wi-Fi lokal tidak terdeteksi di iPhone | Pengurutan IP alfabetis memilih interface virtual `feth2572` (`10.87.117.36`) sebelum `en0` (`192.168.0.101`), dan iOS 14+ memblokir raw multicast UDP `mdns-sd` tanpa entitlement | Query default-route IPv4 OS + filter `feth*`/`utun*`, multi-IP pairing fallback (timeout 4s), dan tambah native iOS Bonjour (`NetServiceBrowser`) di `AppDelegate.swift`. |
| 11 | Stream jalan tapi delay tinggi di Wi-Fi 2.4 GHz | `Sample.duration` tetap 33.33ms bikin jitter buffer WebRTC melar, queue capture/audio terlalu dalam (5 frame video + 16 chunk audio), belum pakai VideoToolbox HW, dan bitrate 4.5 Mbps padat di 2.4 GHz | Implementasi penuh `VideoToolboxEncoder` (`4.18 ms/frame`, zero B-frame), `BoundedQueue(1)` video + `BoundedQueue(8)` audio + wall-clock `Sample.duration`, RTCP NACK/PLI, dan pemilih bitrate `1.5M / 2.5M / 4.0M`. |
| 12 | Audio jitter/patah tiap ~100 ms | FIFO Opus 10 ms (`max_backlog = 30 ms`) memotong audio saat chunk CoreAudio 21.3 ms bertumpuk sisa 9.9 ms + burst 2 paket sekaligus | Ubah ke Opus 20 ms (`960 sample/ch`, `Application::Audio`, 128 kbps), `max_backlog` 120 ms (unit test 20 chunk = 0 drop), `BoundedQueue(8)` audio, clear FIFO on reconnect, dan pacing 8 ms saat rollover. |
| 13 | Input PIN & Manual IP ketutup keyboard iOS | `Padding(bottom: MediaQuery.of(context).viewInsets.bottom)` dihitung dari `context` induk sebelum sheet dibuka (nilai `0`) dan tidak rebuild saat keyboard naik | Pindahkan `MediaQuery.viewInsetsOf(sheetContext).bottom` ke dalam `builder` `showBrutalSheet` + tambah `SafeArea(bottom: bottomInset == 0)` dan regression test keyboard di `theme_test.dart`. |

---

## 7. Keputusan Arsitektur & Deviasi dari Plan Awal
- **Pure-Rust Opus (`opus1` v0.3, BSD-3-Clause):** Dipilih daripada `libopus` C binding karena tidak memerlukan `cmake` atau install `libopus` eksternal di macOS/Linux/Windows.
- **Kamera iOS via `flutter_webrtc` (`getUserMedia` `audio: false`):** Dipilih daripada plugin `camera` terpisah agar tidak terjadi konflik `AVCaptureSession` / `AVAudioSession` dengan stream WebRTC & ReplayKit, sekaligus otomatis mendukung 5 platform.
- **`SignalingMessage::Control { command }`:** Diubah dari tuple variant ke struct variant agar kompatibel penuh dengan `#[serde(tag = "type")]` untuk varian unit (`RequestKeyframe`, `Disconnect`).

---

## 8. Gate Checklist Sebelum Lanjut ke Fase `2`
- [x] Checklist engineering Fase 1 di `docs/PROGRESS.md` diperbarui dan Activity Log diisi.
- [x] Seluruh larangan di `docs/GUIDELINES.md` dipatuhi (auth `/signal` aktif, 0 blur di Stage, kamera `720p30`, `AVAudioSession` non-earpiece, default `STREAM LOCK`, 0 `.unwrap()` di loop media produksi, 0 Electron).
- [x] Release Host `.app` dan signed iOS Profile app ter-install di perangkat target.
- [ ] **Verifikasi akhir oleh user:** Tes langsung `AR Remote Desktop Host.app` → Scan QR di iPhone SE → cek video + audio game + facecam + TikTok Live Screen Broadcast, lalu konfirmasi siap masuk **Fase 2** (Remote Control `CGEvent` + Host **Linux CachyOS Hyprland** PipeWire/VA-API).
