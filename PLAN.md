# AR Remote Desktop — Master Plan & Roadmap

> **Visi:** Sistem **Remote Desktop & Local Screen Mirroring** super ringan berbasis **Rust** dengan **Facecam Overlay bergaya Neobrutalism**, dirancang khusus untuk kebutuhan **TikTok Live** dari iPhone tanpa membebani laptop — sekaligus berfungsi sebagai aplikasi remote desktop multi-platform (**macOS, Linux, Windows, iOS, Android**).

---

## 1. Indeks Dokumentasi Proyek

Seluruh perencanaan proyek ini dipisah per topik agar mudah dirawat, dibaca, dan diaudit di setiap fase:

| Dokumen | Isi & Tanggung Jawab |
| :--- | :--- |
| [PLAN.md](./PLAN.md) | Master plan, profil lingkungan saat ini, prioritas build awal (**Hackintosh dulu**), roadmap Fase 0–5, dan aturan wajib laporan fase. |
| [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md) | Arsitektur Rust-First (`Rust Core + Flutter UI`), diagram sistem & protokol, struktur workspace monorepo, serta deep-dive platform (macOS Hackintosh, Linux CachyOS Hyprland, iOS, Windows, Android). |
| [docs/FEATURES.md](./docs/FEATURES.md) | Katalog lengkap **semua fitur** (`F-01` s/d `F-34`) beserta prioritas, cakupan platform, dan target fasenya. |
| [docs/DESIGN.md](./docs/DESIGN.md) | Sistem desain **Neobrutalism**, design tokens, katalog bentuk facecam & frame, TikTok Live Safe-Area Guide, layout presets, Clean Feed Mode, dan struktur layar. |
| [docs/GUIDELINES.md](./docs/GUIDELINES.md) | **Semua Larangan Keras (Do's & Don'ts)**, **Rekomendasi Teknis Terbaik**, matriks risiko & mitigasi, serta standar kualitas kode & keamanan. |
| [docs/PROGRESS.md](./docs/PROGRESS.md) | **Tracker Progres Utama** yang **WAJIB di-update** setiap selesai task/sub-task dan fase. |
| [docs/phases/TEMPLATE_FASE.md](./docs/phases/TEMPLATE_FASE.md) | Template resmi laporan setiap fase (`docs/phases/FASE_0.md`, `FASE_1.md`, dst.). |

---

## 2. Profil Lingkungan Build Awal (Saat Ini)

Berdasarkan pengecekan langsung di mesin kerja aktif saat ini:

- **Mesin Aktif Saat Ini:** **macOS Hackintosh**
  - **OS:** `macOS 26.7.1` (`x86_64`) — mendukung **ScreenCaptureKit** secara penuh (video + system audio native tanpa driver virtual).
  - **GPU:** `AMD Radeon RX Vega 8` (2 GB VRAM, Metal Supported — Ryzen APU / NootedRed).
  - **Catatan Krusial GPU Hackintosh:** Pada AMD APU Hackintosh, hardware encoding `VideoToolbox` (VCN/VCE) kerap tidak tersedia atau tidak stabil. Karena itu, sejak **Fase 1** `ar-codec` wajib memiliki **1-frame hardware probe** dengan **auto-fallback software encoder low-latency (`x264`/`OpenH264` preset `ultrafast` + `zerolatency` + batas thread CPU)**.
  - **Toolchain Terpasang:** `rustc`, `cargo`, `flutter`, `xcodebuild`, dan `pod` **semuanya sudah tersedia**.
- **Dual-Boot Kedua (Target Fase 2):** **Linux CachyOS + Hyprland (Wayland)** di hardware yang sama — di CachyOS, `AMD Radeon RX Vega 8` mendukung **hardware encoding VA-API (`amdgpu`/`radeonsi`)** secara penuh melalui PipeWire DMA-BUF.
- **Target Client Utama (Fase 1):** **iOS (iPhone)** untuk menerima mirroring layar + audio game, menampilkan overlay kamera Neobrutalism, dan live via **TikTok Live → Mobile Gaming (ReplayKit)**.

---

## 3. Urutan Prioritas Platform

| Urutan | Sisi | Platform | Target Fase |
| :--- | :--- | :--- | :--- |
| **1 (Build Awal)** | **Host** | **macOS (Hackintosh x86_64)** | Fase 1 |
| **1 (Build Awal)** | **Client** | **iOS (iPhone)** | Fase 1 |
| **2** | **Host** | **Linux (CachyOS + Hyprland / Wayland)** | Fase 2 |
| **3** | **Client** | **macOS & Linux Desktop** | Fase 3–4 |
| **4** | **Client** | **Android** | Fase 4 |
| **5** | **Host & Client** | **Windows** | Fase 4 |

---

## 4. Kewajiban Update Progres & Laporan Fase (MANDATORY)

> [!IMPORTANT]
> Aturan berikut bersifat **WAJIB** dan berlaku untuk developer maupun AI agent yang mengerjakan proyek ini:
>
> 1. **Wajib Update [docs/PROGRESS.md](./docs/PROGRESS.md):** Setiap kali sebuah task/sub-task selesai, terblokir, atau berubah status, file `docs/PROGRESS.md` **harus segera diperbarui** (centang checklist, tanggal update, dan ringkasan log perubahan).
> 2. **Wajib Membuat Laporan Fase (`docs/phases/FASE_<N>.md`):** Setiap kali **satu fase dinyatakan selesai**, **WAJIB** membuat file laporan khusus untuk fase tersebut sebelum boleh melangkah ke fase berikutnya:
>    - Selesai Fase 0 → tulis `docs/phases/FASE_0.md`
>    - Selesai Fase 1 → tulis `docs/phases/FASE_1.md`
>    - Selesai Fase 2 → tulis `docs/phases/FASE_2.md`
>    - Selesai Fase 3 → tulis `docs/phases/FASE_3.md`
>    - Selesai Fase 4 → tulis `docs/phases/FASE_4.md`
>    - Selesai Fase 5 → tulis `docs/phases/FASE_5.md`
> 3. **Format Laporan Wajib Mengikuti [docs/phases/TEMPLATE_FASE.md](./docs/phases/TEMPLATE_FASE.md):** Minimal memuat ringkasan hasil, daftar file/fitur yang selesai, bukti verifikasi & metrik performa nyata (CPU, RAM, FPS, latency), kendala yang ditemui + solusinya, keputusan arsitektur (jika ada perubahan), dan status kesiapan menuju fase berikutnya.
> 4. **Gate Antar-Fase:** **Dilarang** memulai implementasi Fase `N+1` apabila `docs/PROGRESS.md` belum diperbarui dan `docs/phases/FASE_N.md` belum ditulis serta diverifikasi.

---

## 5. Roadmap Pengembangan (Hackintosh-First)

### Fase 0 — Fondasi Workspace, Bridge Rust ↔ Flutter & Neobrutalism Kit
- **Tujuan:** Fondasi monorepo siap compile & run di macOS Hackintosh dan iOS, plus library komponen UI Neobrutalism.
- **Deliverables Utama:**
  - Setup Cargo workspace (`crates/ar-protocol`, `ar-capture`, `ar-codec`, `ar-input`, `ar-transport`, `ar-host`, `ar-client-ffi`).
  - Setup Flutter client (`apps/client`) dengan `flutter_rust_bridge` v2 terhubung & teruji (panggil fungsi ping/healthcheck Rust dari Flutter di macOS & iOS).
  - Implementasi **Neobrutalism Design System** di Flutter (`BrutalTheme`, `BrutalCard`, `BrutalButton`, `BrutalBadge`, `BrutalSheet`, tipografi `Space Grotesk` + `JetBrains Mono`).
  - Verifikasi build & deploy aplikasi kosong ke iPhone fisik via Xcode.
- **Output Laporan Wajib:** `docs/phases/FASE_0.md` + update `docs/PROGRESS.md`.

### Fase 1 — MVP Mirroring & Facecam Studio: macOS (Hackintosh) → iOS
- **Tujuan:** Validasi end-to-end pertama: layar + suara laptop Hackintosh tampil mulus di iPhone dengan overlay facecam Neobrutalism dan bisa dipakai tes TikTok Live / Screen Broadcast.
- **Deliverables Utama:**
  - `ar-capture` (macOS): Capture layar + system audio via **ScreenCaptureKit** (native macOS 26.7.1, tanpa driver virtual).
  - `ar-codec`: Video encoder H.264 dengan **VideoToolbox 1-frame probe + auto-fallback SW encoder (`ultrafast`/`zerolatency`, thread-capped)** + Opus audio encoder.
  - `ar-transport` & `ar-host`: Local WebRTC host, HTTP/WS signaling LAN, **mDNS auto-discovery**, **QR Code + 6-digit PIN pairing**, dan enkripsi DTLS-SRTP.
  - `apps/client` (iOS): Radar discovery + scan QR → Stage canvas (hardware decode VideoToolbox) → **Facecam Overlay v1** (drag, pinch-resize, pilihan bentuk: Circle, Square, Squircle, Hexagon, Vertical Card; custom warna border & hard shadow) → **Clean Feed Mode**.
  - Tuning `AVAudioSession` (`.playAndRecord` + `.mixWithOthers`) untuk kompatibilitas iOS ReplayKit (TikTok Live) + Audio Mixer sederhana.
- **Validasi Wajib:** Tes main game di Hackintosh sambil mirror ke iPhone + Screen Broadcast; catat FPS, latency (ms), beban CPU laptop, dan suhu iPhone di `FASE_1.md`.
- **Output Laporan Wajib:** `docs/phases/FASE_1.md` + update `docs/PROGRESS.md`.

### Fase 2 — Remote Desktop Control & Dukungan Host CachyOS (Hyprland)
- **Tujuan:** Menambahkan fungsi Remote Desktop penuh (mouse & keyboard) serta dukungan OS dual-boot kedua (**Linux CachyOS + Hyprland** dengan hardware encode VA-API).
- **Deliverables Utama:**
  - `ar-input` (macOS): `CGEvent` mouse & keyboard injection + pengecekan izin Accessibility.
  - `ar-capture` (Linux Hyprland): `xdg-desktop-portal-hyprland` (`ashpd` + `restore_token`) + **PipeWire video (DMA-BUF)** + **PipeWire audio** (system & per-app).
  - `ar-codec` (Linux): **VA-API hardware encoding** untuk AMD Radeon RX Vega 8 (`amdgpu`/`radeonsi`) + NVENC opsional + SW fallback.
  - `ar-input` (Linux Hyprland): `libei` / `RemoteDesktop` portal + fallback `/dev/uinput`.
  - Client Remote UX: Toggle `STREAM LOCK` vs `REMOTE MODE`, touchpad & direct-touch, virtual keyboard + tombol cepat (`Esc`, `Tab`, `Alt+Tab`, `Cmd/Super`, `F11`).
- **Output Laporan Wajib:** `docs/phases/FASE_2.md` + update `docs/PROGRESS.md`.

### Fase 3 — TikTok Live Pro Studio & USB Low-Latency Mode
- **Tujuan:** Menyempurnakan pengalaman live streaming TikTok dan memberikan jalur koneksi kabel anti-lag.
- **Deliverables Utama:**
  - **Preset Layout TikTok:** Portrait `9:16` Split-Screen (game pan/zoom di atas + kamera di bawah), Portrait Full-Crop, dan Landscape Full + Floating Facecam.
  - **TikTok Live Safe-Area Guide:** Overlay panduan area komentar, gift, profil, dan tombol kanan saat mode edit (hilang otomatis di Clean Feed Mode).
  - **Saved Presets / Profil Game:** Simpan konfigurasi posisi, bentuk, warna border, dan layout per game.
  - **USB Connection Mode:** Auto-deteksi koneksi kabel iPhone (`usbmuxd` / USB Tethering) untuk latency < 20ms sambil charging.
  - **Host Companion Mini-UI:** System tray / jendela kecil bergaya Neobrutalism untuk QR pairing, pilih monitor/window, pantau CPU/encoder, dan kill-switch instan.
- **Output Laporan Wajib:** `docs/phases/FASE_3.md` + update `docs/PROGRESS.md`.

### Fase 4 — Ekspansi Multi-Platform Penuh (Windows, Android, Desktop Client)
- **Tujuan:** Mencapai target penuh 5 platform (Windows, macOS, Linux, iOS, Android) dengan remote desktop 2 arah.
- **Deliverables Utama:**
  - Host Windows: DXGI Desktop Duplication (`windows-capture`), WASAPI Loopback, NVENC/QSV/AMF hardware encoder, dan Win32 `SendInput`.
  - Client Android: CameraX overlay + MediaCodec hardware decode + audio mixing.
  - Client Desktop (macOS, Linux, Windows): Shortcut keyboard penuh, multi-monitor switching, clipboard sync.
- **Output Laporan Wajib:** `docs/phases/FASE_4.md` + update `docs/PROGRESS.md`.

### Fase 5 — Ekstensi Opsional (Remote Internet & Direct RTMP)
- **Tujuan:** Fitur skala lanjut setelah seluruh core lokal stabil.
- **Deliverables Utama:**
  - Remote desktop lintas internet via NAT traversal (STUN/TURN) atau integrasi seamless Tailscale/WireGuard.
  - Direct RTMP output dari Client (iOS/Android) untuk akun yang memiliki Stream Key TikTok/YouTube/Twitch.
- **Output Laporan Wajib:** `docs/phases/FASE_5.md` + update `docs/PROGRESS.md`.
