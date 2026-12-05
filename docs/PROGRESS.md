# AR Remote Desktop — Progress Tracker & Phase Log

> [!IMPORTANT]
> **KEWAJIBAN UPDATE PROGRES (MANDATORY):**
> 1. File ini **WAJIB diperbarui setiap kali** ada task/sub-task yang selesai, berubah status, atau menemui blocker.
> 2. Setiap kali satu fase selesai **100%**, **WAJIB** membuat laporan lengkap di `docs/phases/FASE_<N>.md` (mengacu ke [TEMPLATE_FASE.md](./phases/TEMPLATE_FASE.md)) dan menautkannya pada tabel di bawah ini sebelum mulai mengerjakan fase berikutnya.

**Terakhir Diperbarui:** `2026-12-05`  
**Fase Aktif Saat Ini:** `Fase 1 — MVP Mirroring & Facecam Studio (macOS Hackintosh → iOS), BUILD & DEPLOY SELESAI (Menunggu Uji Live oleh User)`  
**Lingkungan Build Aktif:** `macOS 26.7.1 (x86_64 Hackintosh)` • `AMD Radeon RX Vega 8` • Target Client: `iOS (iPhone SE, com.arremote.arClient)`

---

## 1. Dashboard Status Fase

| Fase | Judul | Target Utama | Status | Laporan Fase |
| :---: | :--- | :--- | :---: | :--- |
| **Fase 0** | Fondasi Workspace, Bridge Rust ↔ Flutter & Neobrutalism Kit | macOS Hackintosh + iOS | ✅ SELESAI | [docs/phases/FASE_0.md](./phases/FASE_0.md) |
| **Fase 1** | MVP Mirroring & Facecam Studio (Hackintosh → iOS) | macOS Hackintosh → iOS | 🟡 SIAP UJI LIVE | [docs/phases/FASE_1.md](./phases/FASE_1.md) |
| **Fase 2** | Remote Desktop Control & Host Linux CachyOS (Hyprland) | macOS + CachyOS Hyprland → iOS | ⬜ Belum Mulai | `docs/phases/FASE_2.md` *(belum dibuat)* |
| **Fase 3** | TikTok Live Pro Studio & USB Low-Latency Mode | macOS + CachyOS + iOS | ⬜ Belum Mulai | `docs/phases/FASE_3.md` *(belum dibuat)* |
| **Fase 4** | Ekspansi Multi-Platform Penuh (Windows, Android, Desktop Client) | 5 Platform Penuh | ⬜ Belum Mulai | `docs/phases/FASE_4.md` *(belum dibuat)* |
| **Fase 5** | Ekstensi Opsional (Remote Internet & Direct RTMP) | Semua Platform | ⬜ Belum Mulai | `docs/phases/FASE_5.md` *(belum dibuat)* |

---

## 2. Checklist Detail Per Fase

### Fase 0 — Fondasi Workspace, Bridge Rust ↔ Flutter & Neobrutalism Kit
- [x] Verifikasi `flutter doctor`, target Rust iOS (`aarch64-apple-ios`, `aarch64-apple-ios-sim`), dan koneksi Xcode ke iPhone.
- [x] Buat `.gitignore` dan struktur Cargo workspace (`crates/ar-protocol`, `ar-capture`, `ar-codec`, `ar-input`, `ar-transport`, `ar-host`, `ar-client-ffi` — package FFI: `ar_client_ffi`).
- [x] Inisialisasi Flutter project (`apps/client`) untuk iOS, macOS, Linux, Windows, Android.
- [x] Setup & verifikasi `flutter_rust_bridge` v2.13.0.
- [x] Implementasi Neobrutalism Design System (`BrutalTheme`, `BrutalCard`, `BrutalButton`, `BrutalBadge`, `BrutalSheet`, `BrutalSlider`, `BrutalToggle`, 6 bentuk facecam, font offline `Space Grotesk` + `JetBrains Mono`).
- [x] Deploy aplikasi kerangka ke iPhone fisik via Xcode & `xcrun devicectl`.
- [x] **WAJIB:** Tulis laporan [docs/phases/FASE_0.md](./phases/FASE_0.md) dan update status tabel.

### Fase 1 — MVP Mirroring & Facecam Studio (macOS Hackintosh → iOS)
- [x] `ar-protocol`: Tipe signaling, QR payload, telemetry, session config, input event, dan kontrak JSON Dart↔Rust teruji (9 unit test lolos).
- [x] `ar-capture` (macOS): Backend `ScreenCaptureKit` (`crates/ar-capture/src/macos.rs`) diperbaiki penuh — NV12 big-endian (`from_be_bytes`), batas `minimumFrameInterval` sesuai FPS, strip GPU row-stride padding (planar NV12 & non-planar BGRA), dan konversi audio `CMBlockBuffer` non-interleaved stereo → interleaved Float32 48kHz PCM + handle receiver audio independen (`F-01`).
- [x] `ar-codec`: Probe VideoToolbox (`videotoolbox.rs`) + OpenH264 BSD low-latency dengan `intra_frame_period` periodik 2 detik + validasi buffer aman (`sw_h264.rs`, `34ms` IDR 720p di `--release`) + **Pure-Rust Opus stereo encoder (`opus1`, `opus_enc.rs`, 20ms @ 48kHz)** (`F-02`).
- [x] `ar-transport` & `ar-host`: Arsitektur **Host = WebRTC Offerer** sesuai `ARCHITECTURE.md` (video H.264 + audio Opus + 3 DataChannels, negotiated payload types via `RtpSender::get_parameters`, bind LAN IPv4 non-link-local, trickle ICE, keyframe pulse otomatis saat peer connect + `RequestKeyframe`/`MuteAudio`), autentikasi wajib WS `/signal?token=...` (reject `401` tanpa token), 1-step `/pair/qr` & 6-digit `/pair`, mDNS IPv4 ranking (`F-09`, `F-10`, `F-31`, `F-33`).
- [x] `ar-host-ui`: Sinkronisasi 1 `PairingBundle` antara QR GUI & server + **auto-refresh QR & PIN otomatis** saat habis/terpakai + countdown badge + tombol manual `↻ NEW QR / PIN`, tema **Neobrutalism** penuh, indikator izin Screen Recording, status telemetry live, tombol `■ STOP / KILL SWITCH`, build **`--release`** (`AR Remote Desktop Host.app` 12 MB di root & `~/Applications`).
- [x] `apps/client` (iOS): UI Discovery Neobrutalism bersih dengan 1-step **Scan QR → auto Pair & Mirror**, mDNS auto-radar + modal PIN 6-digit, Manual IP fallback; WebRTC Answerer + live Telemetry HUD + Wakelock + `RepaintBoundary` terpisah.
- [x] Facecam Overlay Studio v1, **Split-Screen Layout & Rotasi**: Kamera iPhone nyata `720p @ 30fps` (`audio: false`, default OFF), 3 mode layout kanvas (**`FLOATING`**, **`GAME ATAS`** / Webcam bawah, **`CAM ATAS`** / Game bawah — otomatis `Row` saat landscape) + slider **rasio split (`25%–75%`)** & tombol tukar posisi, zoom/pan/`FIT`/`FILL` independen untuk Screen Mirror maupun panel Webcam, **rotasi `0°/90°/180°/270°` per layer (Screen & Webcam)**, **kunci orientasi layar HP (`AUTO`/`PORTRAIT`/`LANDSCAPE`)**, drag/pinch + slider presisi & 4 snap sudut, 6 bentuk Neobrutalism, Flash LED + brightness, dan **Studio Presets persisten** (`F-15`–`F-18`, `F-20`, `F-22`).
- [x] Clean Feed Mode (`F-19`, exit via 3-finger tap / long-press sudut kanan atas) & default `STREAM LOCK` (`F-27`).
- [x] Native Swift `AVAudioSession` (`.playAndRecord` + `.default` + `.mixWithOthers` + `.defaultToSpeaker` + `48 kHz` + auto-recovery interruption) di `AppDelegate.swift` + `Helper.setAppleAudioConfiguration` + Audio Mixer terhubung ke remote Opus track + **Real-Time Mic VU Meter (`AVAudioEngine` tap, otomatis mati saat sheet ditutup)** (`F-24`, `F-25`).
- [x] Build signed iOS Profile app (`53.7 MB`) dan install langsung ke iPhone SE (`com.arremote.arClient`).
- [ ] **Uji nyata oleh user:** Jalankan `AR Remote Desktop Host.app` di Hackintosh → Scan QR dari iPhone SE → verifikasi video + suara game + facecam + tes Screen Broadcast / TikTok Live, lalu lengkapi tabel metrik live di `docs/phases/FASE_1.md`.
- [x] **WAJIB:** Tulis laporan [docs/phases/FASE_1.md](./phases/FASE_1.md) (bagian engineering & deploy selesai; kolom metrik uji live fisik siap dilengkapi pasca tes user).

### Fase 2 — Remote Desktop Control & Host CachyOS (Hyprland)
- [ ] `ar-input` (macOS): `CGEvent` mouse & keyboard injection + cek izin Accessibility.
- [ ] `ar-capture` (Linux Hyprland): `xdg-desktop-portal-hyprland` (`ashpd` + `restore_token`) + PipeWire DMA-BUF video & system/per-app audio (`F-04`, `F-05`).
- [ ] `ar-codec` (Linux): VA-API hardware encoder untuk AMD Radeon RX Vega 8 + NVENC opsional (`F-06`).
- [ ] `ar-input` (Linux Hyprland): `libei` / `RemoteDesktop` portal + `/dev/uinput` fallback.
- [ ] Client Remote Mode: Touchpad, direct-touch, virtual keyboard, dan OS Quick Keys (`F-28`, `F-29`).
- [ ] Audio interruption recovery (`F-26`) & Host active indicator / kill-switch (`F-34`).
- [ ] **WAJIB:** Tulis laporan `docs/phases/FASE_2.md` dan update status tabel di atas.

### Fase 3 — TikTok Live Pro Studio & USB Low-Latency
- [x] TikTok Layout Presets: `FLOATING`, Split-Screen `GAME ATAS` / `CAM ATAS` (dengan rasio split, pan/zoom & rotasi independen untuk Screen & Webcam, serta kunci orientasi HP) (`F-20`). *(Sudah selesai di Fase 1.)*
- [ ] TikTok Live Safe-Area Guide saat mode edit (`F-21`). *(Sudah ada versi dasar di Stage, penyempurnaan bersama preset 9:16 di Fase 3.)*
- [x] Saved Studio Presets per game (`F-22`). *(Sudah selesai di Fase 1: `StudioPresetStore` persisten JSON + UI `PRESETS` buat/muat/update/hapus + auto-simpan sesi terakhir.)*
- [ ] USB Low-Latency auto-detect (`usbmuxd` / USB Tethering) (`F-13`).
- [ ] Host Companion Mini-UI Neobrutalism + multi-monitor/window selector (`F-07`, `F-32`). *(Versi dasar sudah aktif di `ar-host-ui`, tambah pilih monitor/window di Fase 3.)*
- [ ] **WAJIB:** Tulis laporan `docs/phases/FASE_3.md` dan update status tabel di atas.

### Fase 4 — Ekspansi Multi-Platform Penuh
- [ ] Host Windows: DXGI Desktop Duplication, WASAPI Loopback, NVENC/QSV/AMF, `SendInput` (`F-08`).
- [ ] Client Android: CameraX + MediaCodec + audio mixing.
- [ ] Client Desktop (macOS, Linux, Windows): Full keyboard, mouse presisi, clipboard sync (`F-30`).
- [ ] **WAJIB:** Tulis laporan `docs/phases/FASE_4.md` dan update status tabel di atas.

### Fase 5 — Ekstensi Opsional (Remote Internet & Direct RTMP)
- [ ] Remote lintas internet (STUN/TURN / Tailscale) (`F-14`).
- [ ] Direct RTMP Broadcast dari HP (`F-23`).
- [ ] **WAJIB:** Tulis laporan `docs/phases/FASE_5.md` dan update status tabel di atas.

---

## 3. Activity Log

| Tanggal | Fase | Ringkasan Perubahan | Oleh |
| :--- | :---: | :--- | :--- |
| `2026-12-04` | Setup | Cek lingkungan Hackintosh (`macOS 26.7.1 x86_64`, `AMD Radeon RX Vega 8`, toolchain lengkap). Memecah dokumentasi ke `PLAN.md`, `docs/ARCHITECTURE.md`, `docs/FEATURES.md`, `docs/DESIGN.md`, `docs/GUIDELINES.md`, `docs/PROGRESS.md`, dan `docs/phases/TEMPLATE_FASE.md`. | Agent |
| `2026-12-04` | Fase 0 | Workspace 7 crate Rust + Flutter client FRB v2.13.0 + Neobrutalism kit + deploy iPhone fisik selesai. `docs/phases/FASE_0.md` ditulis. | Agent |
| `2026-12-04` | Fase 1 | Audit penuh codebase dan perbaikan seluruh bug fatal: sinkronisasi QR/PIN `ar-host-ui`↔`ar_host::run_with_bundle` + tema Neobrutalism + Kill-Switch; fix `ScreenCaptureKit` NV12 `from_be_bytes`, stride stripping, BGRA non-planar, batas FPS, dan audio non-interleaved stereo; tambah pure-Rust Opus encoder (`opus1`) + periodic IDR OpenH264; balik WebRTC ke **Host = Offerer** (H.264 + Opus + 3 DataChannels, negotiated payload types, LAN IPv4 binding, trickle ICE, force keyframe on connect); tutup celah keamanan `/signal?token=...` (401 tanpa token) + 1-step `/pair/qr`; pasang **kamera iPhone nyata `720p30`** di `FacecamFrame`, `AVAudioSession` ReplayKit di `AppDelegate.swift` + `Helper.setAppleAudioConfiguration`, Wakelock, Audio Mixer aktif, Telemetry real-time, dan UI Discovery bersih. Total **48 Rust test PASS** (0 warning), **5 Flutter test PASS**, `flutter analyze` bersih. Build `--release` `AR Remote Desktop Host.app` (12 MB) + signed iOS Profile app (`53.5 MB`) ter-install di iPhone SE. Laporan `docs/phases/FASE_1.md` ditulis. | Agent |
| `2026-12-04` | Fase 1 | Fix 2 bug visual kotak hitam dari uji screenshot user: (1) hapus `boxShadow` pada container viewfinder transparan di `qr_scanner_screen.dart`; (2) ganti layer `Order::Background` di `ar-host-ui` ke `egui::Frame::shadow` + render QR vector crisp (`paint_qr`) + `ScrollArea` + tombol 1-klik `BUKA IZIN SCREEN RECORDING`. Inisialisasi repo **local git** (`main`, commit `28df855`) dengan `.gitignore` lengkap (`Pods/`, `target/`, `build/`, `*.app/`). Rebuild `--release` Host `.app` dan deploy ulang signed iOS Profile build (`53.5 MB`) ke iPhone SE. | Agent |
| `2026-12-04` | Fase 1 | Fix pairing hang & Wi-Fi discovery kosong di iPhone: (1) filter interface virtual (`feth*`, `utun*`, `awdl*`, dll.) & prioritaskan IP default-route OS (`en0: 192.168.0.101`) agar `feth2572 (10.87.117.36)` tidak lagi terpilih di QR/mDNS/WebRTC; (2) multi-IP pairing fallback dengan timeout 4 detik di `pairing_client.rs`; (3) tambah **native iOS Bonjour discovery (`NetServiceBrowser` via `mDNSResponder`)** di `AppDelegate.swift` + `IosSystemBridge` + cache token paired untuk 1-tap reconnect di `DiscoveryScreen`. 49 Rust test PASS, 5 Flutter test PASS, rebuild `--release` Host `.app` & deploy ulang iOS (`53.6 MB`) ke iPhone SE. | Agent |
| `2026-12-04` | Fase 1 | **Optimasi Ultra-Low Latency:** (1) implementasi penuh `VideoToolboxEncoder` (`RealTime=true`, `AllowFrameReordering=false` zero B-frame, H.264 Baseline Annex-B SPS/PPS+IDR) — terukur nyata **`4.18 ms/frame` (~239 max FPS)** `ENC: VT-HW` di Hackintosh AMD RX Vega 8!; (2) tuning `OpenH264` fallback (`Complexity::Low`, `max_slice_len(1150)`, `skip_frames(true)`) turun ke **`9.79 ms/frame` (~102 max FPS)**; (3) perbaiki `Sample.duration` memakai wall-clock elapsed nyata (atasi jitter buffer WebRTC melar 1–2s); (4) pangkas antrean capture video ke `BoundedQueue(1)` & audio ke `BoundedQueue(3)` + **Opus 10 ms** + RTCP `nack`/`pli`/`fir`; (5) tambah pemilih bitrate `1.5M (2.4GHz) / 2.5M / 4.0M (5GHz/USB)` di `ar-host-ui`. Rebuild `--release` Host `.app`. | Agent |
| `2026-12-04` | Fase 1 | **Fix Audio Jitter:** Kembalikan Opus ke frame standar WebRTC **20 ms (`960 sample/ch`, `Application::Audio`, `128 kbps`, `packet_loss_perc=5`)** agar cocok 1:1 dengan chunk CoreAudio `1024 sample (~21.3 ms)` tanpa burst; naikkan `max_backlog` FIFO ke `120 ms` (memperbaiki bug drop audio tiap ~100 ms pada FIFO 30 ms) + `BoundedQueue(8)` audio + clear FIFO saat connect/mute + pacing 8 ms saat rollover 2 paket. Rebuild `--release` Host `.app`. | Agent |
| `2026-12-05` | Fase 1 | **Studio Presets, Flash, Mic Gain, Default CAM OFF & Smoothness Polish:** (1) Host pakai `RwLock` peer slot (0 contention video↔audio), metronome pacing audio 20 ms, constrained VBR Opus, dan `DataRateLimits` 1.4x di VideoToolbox; (2) iOS `AppDelegate.swift` tambah native Rear LED Torch (`setCameraTorch` + brightness), `AVAudioSession.setInputGain` (`setMicGain`/`getMicGainStatus`), tuning `48 kHz` + `10 ms` IO buffer, dan `getSupportDir`; (3) Kamera default **OFF** saat konek; (4) tambah sistem **Studio Presets** persisten (`studio_preset.dart` + `preset_test.dart`, starter presets + simpan/load/update/hapus + auto-ingat sesi terakhir); (5) pasang tombol `FLASH`, `PRESETS`, dan slider `IPHONE MIC GAIN` di `StageScreen`. 49 Rust test + 6 Flutter test PASS, `flutter analyze` bersih, rebuild `--release` Host `.app` & deploy iOS (`53.6 MB`) ke iPhone SE. | Agent |
| `2026-12-05` | Fase 1 | **Real-Time Mic VU Meter, Screen Mirror Position/Zoom & Webcam Sliders:** (1) tambah `MicLevelMonitor` (`AVAudioEngine` input tap, RMS → dBFS + attack/release smoothing, hanya aktif saat Audio Mixer terbuka & otomatis `stop()` saat ditutup agar 0 gangguan ke ReplayKit) di `AppDelegate.swift` + `BrutalLevelMeter` 18-segmen di `brutal_widgets.dart`; (2) tambah tombol & sheet setengah layar `SCREEN` (`SCREEN MIRROR`: zoom `40%–250%`, posisi X/Y, `FIT`/`FILL`, preset cepat `CENTER FIT`, `TOP HALF 9:16`, `ZOOM 1.5×`, `RESET`) dengan persistensi ke `StudioPreset`; (3) tambah slider `WEBCAM SIZE`, `POSISI X`, `POSISI Y`, dan 4 tombol snap sudut (`↖ KIRI ATAS`, `↗ KANAN ATAS`, `↙ KIRI BAWAH`, `↘ KANAN BAWAH`) di `CAM STUDIO` (sheet setengah layar `maxHeightFraction: 0.50`, `scrim: false`) agar ramah layar kecil iPhone SE. 6/6 Flutter test PASS, `flutter analyze` bersih, build & deploy iOS Profile (`53.7 MB`) ke iPhone SE. | Agent |
| `2026-12-05` | Fase 1 | **Split-Screen Canvas (Webcam Atas/Bawah seperti Screen) & Fitur Rotasi:** (1) tambah `StageLayoutMode` (`FLOATING`, `GAME ATAS`, `CAM ATAS`, otomatis berdampingan `Row` di landscape) + slider `RASIO SPLIT` (`25%–75%`), quick chips (`40/60`, `50/50`, `60/40`), tombol `⇅ TUKAR POSISI`, dan divider Neobrutalism di `stage_screen.dart`; (2) di mode Split, panel Webcam memiliki kontrol zoom (`40%–250%`), pan X/Y, `FIT`/`FILL`, dan tap langsung untuk `CAM ON`; (3) tambah rotasi independen `0° / 90° / 180° / 270°` + tombol cepat `↻ +90°` untuk Screen Mirror maupun Webcam (`RotatedBox`) serta **Orientasi Layar HP (`AUTO` / `PORTRAIT` / `LANDSCAPE`)** via `SystemChrome.setPreferredOrientations` (otomatis reset saat keluar Stage); (4) tambah starter preset `TIKTOK SPLIT 50/50` dan simpan seluruh field layout/rotasi ke `StudioPresetStore`. 6/6 Flutter test PASS, `flutter analyze` bersih, build & deploy iOS Profile (`53.7 MB`) ke iPhone SE. | Agent |
| `2026-12-05` | Fase 1 | **Fix Keyboard Menutupi Input PIN & Manual IP:** Pindahkan baca `MediaQuery.viewInsetsOf(sheetContext).bottom` ke dalam `builder` `showBrutalSheet` (`brutal_widgets.dart`) agar semua bottom sheet otomatis naik di atas keyboard iOS; rapikan modal PIN & Manual IP (`discovery_screen.dart`: angka besar 6-digit + counter `0/6`, formatter angka, tombol tutup `✕`, `TextInputAction.next/done`), `AlertDialog(scrollable: true)` pada Simpan Preset, dan tambah regression test keyboard inset di `theme_test.dart`. 7/7 Flutter test PASS, `flutter analyze` bersih, rebuild & deploy iOS Profile (`53.7 MB`) ke iPhone SE. | Agent |
| `2026-12-05` | Fase 1 | **AI Remove Background (Apple Vision), Host QR Auto-Refresh & Live Chat via Link:** (1) Host Rust (`ar-host`, `ar-host-ui`): tambah `run_with_controls` dengan rotator task 1-detik yang otomatis memperbarui `PairingBundle` (QR + PIN + IP LAN terbaru) saat expired atau sudah dipakai tanpa memutus sesi WebSocket aktif + badge countdown `AUTO-REFRESH: XXS` + tombol `↻ NEW QR / PIN SEKARANG`; rebuild `--release` `AR Remote Desktop Host.app` (`12 MB`, disalin ke `~/Applications`); (2) iOS `AppDelegate.swift` + `FacecamController`: tambah `SegmentedCameraController` berbasis Apple Neural Engine (`VNGeneratePersonSegmentationRequest` + Metal `CIContext` + zero-copy `FlutterTexture` BGRA premultiplied alpha) untuk mode `CUTOUT` (transparan di atas game), `GREEN`, `DARK`, `PAPER`, `YELLOW`, `MINT`; (3) tambah `LiveChatController` (`live_chat_service.dart` + `chat_test.dart`) untuk YouTube Live (native `get_live_chat`), Twitch (native IRCv3 WebSocket anonim), serta native transparent iOS `WKWebView` (`ChatWebViewFactory`) untuk TikFinity TikTok Chat Widget / StreamElements / Streamlabs + menu `CHAT` (posisi, lebar/tinggi, tembus sentuh, tampil/sembunyi di Clean Mode, `+ TEST CHAT`). 49/49 Rust test + 11/11 Flutter test PASS, `flutter analyze` bersih, signed iOS Profile build berhasil (`54.1 MB`; menunggu iPhone SE tersambung kembali untuk install via `devicectl`). | Agent |
