# AR Remote Desktop — Sistem Desain Neobrutalism & UX

Dokumen ini menjadi acuan resmi visual, interaksi, dan komponen UI untuk **AR Remote Desktop** lintas 5 platform (iOS, Android, macOS, Linux, Windows) dengan estetika **Neobrutalism**.

---

## 1. Kenapa Neobrutalism Cocok untuk Aplikasi Ini?

1. **Identitas Visual Kuat di TikTok Live:** Di tengah layar live yang sering penuh teks dan elemen datar, bingkai facecam dengan garis hitam tebal (`3px–4px`) dan *hard offset shadow* warna neon langsung memberi karakter khas dan profesional.
2. **Keunggulan Performa & Termal di iPhone (0-Blur GPU Cost):** Desain modern berbasis *glassmorphism* (`BackdropFilter` / frosted blur) sangat mahal di GPU mobile — apalagi ketika iPhone sekaligus menjalankan decode video 60fps + live camera + ReplayKit broadcast. Neobrutalism memakai **warna solid + garis tegas + bayangan tanpa blur (`blurRadius: 0`)**, sehingga sangat ringan dan menjaga suhu iPhone tetap dingin.
3. **Keterbacaan Instan Saat Sedang Main Game:** Kontras ekstrem membuat badge status (`60 FPS`, `18 ms`, `STREAM LOCK`, `LIVE`) langsung terbaca sekilas mata tanpa perlu fokus lama.

---

## 2. Design Tokens

### A. Palet Warna (Dual-Context: Paper Light & Brutal Stage Dark)
Halaman manajemen (Discovery, Pairing, Settings) memakai **Warm Paper Light** yang segar dan tajam, sedangkan halaman **Live Stage** memakai **Brutal Pitch Dark** agar fokus penuh tertuju pada layar game dan facecam.

| Token | Hex | Kegunaan Utama |
| :--- | :--- | :--- |
| `bgPaper` | `#FFFDF5` | Background utama halaman Discovery, Pairing, Settings, Bottom Sheet |
| `bgPaperAlt` | `#F3EFE0` | Surface sekunder / input field / card tidak aktif |
| `bgStage` | `#0F0F12` | Canvas gelap di layar Live Stage (kontras maksimal untuk game) |
| `inkBlack` | `#0A0A0A` | Warna **semua border**, **hard shadow**, dan teks utama di permukaan terang |
| `inkWhite` | `#FFFFFF` | Teks kontras di permukaan gelap |
| `accentYellow` | `#FFE500` | **Primary CTA**, highlight aktif, tombol Scan QR / Connect, preset border favorit |
| `accentMagenta` | `#FF3B7F` | Status `LIVE` / kamera aktif / tombol Disconnect / peringatan kritis |
| `accentMint` | `#00E599` | Status terkoneksi sehat, latency hijau, encoder `HW` aktif |
| `accentBlue` | `#4D96FF` | Status `REMOTE MODE` aktif, kontrol keyboard/shortcut |
| `accentOrange` | `#FF7A00` | Peringatan non-fatal (misal `SW Fallback`, bitrate drop, Wi-Fi 2.4GHz) |
| `surfaceDanger` | `#FF4D4D` | Error koneksi, izin ditolak, tombol Revoke/Kill-Switch |

### B. Border, Sudut & Hard Shadow
- **Border Stroke Standar:** `2.5px` (komponen kecil/badge), `3.0px` (card, tombol, sheet), `3.5px–4.0px` (frame facecam overlay). Selalu solid `#0A0A0A`.
- **Border Radius:**
  - Card & Tombol: `4px` atau `6px` (tegas tapi tetap enak disentuh jari di layar HP).
  - Badge / Pill Status: `2px` (kotak tegas ala stiker label).
  - Frame Kamera: Dapat dipilih bebas oleh pengguna (lihat Bagian 4).
- **Hard Offset Shadow (`blurRadius: 0`, `spreadRadius: 0`):**
  - Default Elevated (`Card`, `Primary Button`, `Facecam Frame`): `Offset(4, 4)` warna `#0A0A0A` (atau warna aksen neon khusus pada facecam di latar gelap).
  - Floating Sheet / Modal: `Offset(6, 6)` warna `#0A0A0A`.
  - **Pressed / Tactile State:** Saat tombol ditekan, komponen bergeser `translate(2px, 2px)` dan shadow menyusut ke `Offset(2, 2)` selama `80ms` → memberikan sensasi tombol fisik mekanikal!

### C. Tipografi
- **Heading & Label Tombol:** `Space Grotesk` (Weight `700` Bold) atau `Archivo Black`, banyak menggunakan `UPPERCASE` dengan `letterSpacing: +0.6` untuk label/badge/tombol aksi.
- **Body Text:** `Space Grotesk` (`500` Medium / `600` SemiBold) — hindari font terlalu tipis (`300` Light) karena akan kalah dengan border tebal Neobrutalism.
- **Telemetry & Teknis (FPS, Ping, IP, Bitrate, PIN):** `JetBrains Mono` (`700` Bold) dengan `FontFeature.tabularFigures()` wajib aktif agar angka ping/FPS yang berubah cepat tidak membuat layout bergeser-geser.

---

## 3. Pustaka Komponen Inti (`apps/client/lib/theme/`)

Semua layar wajib dibangun dari komponen Neobrutalism standar ini agar konsisten di 5 platform:
1. **`BrutalCard`**: Kotak border `3px` + hard shadow `Offset(4, 4)` + warna latar kustom.
2. **`BrutalButton`**: Mendukung animasi tekan mekanikal (`translate + shadow shrink`), varian `primary` (Yellow), `danger` (Magenta/Red), `mint`, `blue`, dan `ghost`.
3. **`BrutalBadge`**: Label kotak kompak (`border: 2px`, monospace bold) untuk tag OS (`MACOS`, `CACHYOS`, `WIN`), status (`60 FPS`, `19 ms`, `ENC: SW`, `LOCKED`).
4. **`BrutalSheet`**: Bottom sheet / side drawer Neobrutalism tanpa backdrop blur (cukup scrim gelap transparan tipis `Colors.black38` atau tanpa scrim saat mengatur kamera agar perubahan di layar langsung terlihat real-time!).
5. **`BrutalSlider`**: Slider audio mixer & ketebalan border dengan track kotak tebal (`10px`) berborder hitam dan thumb persegi bertangkai tegas.
6. **`BrutalToggle`**: Switch biner keras untuk `STREAM LOCK` ↔ `REMOTE MODE` dan `CAM ON` ↔ `CAM OFF`.

---

## 4. Desain Facecam Overlay Studio & TikTok Live UX

### A. Katalog Bentuk Facecam (`FacecamShape`)
Setiap bentuk dirender menggunakan `CustomClipper<Path>` untuk memotong tekstur kamera + `CustomPainter` untuk menggambar border tebal dan *hard offset shadow* mengikuti kontur bentuknya secara presisi:
1. **`Circle`** — Lingkaran klasik dengan border hitam `3.5px` + offset shadow neon/hitam.
2. **`BrutalSquare`** — Kotak `1:1` sudut `0px`, tampilan paling tegas ala poster brutalist.
3. **`Squircle`** — Kotak sudut tumpul `20px` (balance antara modern & brutalist).
4. **`VerticalCard`** — Rasio `3:4` atau `9:16` mini untuk memperlihatkan bahu/ekspresi lebih luas.
5. **`Chamfered`** — Persegi dengan sudut diagonal terpotong (*cyber-brutalist bevel*).
6. **`Hexagon`** — Segi enam geometris.

### B. Kustomisasi Frame Facecam
- **Border Width:** `0px` (Frameless/Clean), `3px` (Standard), `5px` (Heavy Brutal).
- **Border Color:** `#0A0A0A` (Black), `#FFFFFF` (White), `#FFE500` (Yellow), `#FF3B7F` (Magenta), `#00E599` (Mint).
- **Hard Shadow Color:** Bisa dimatikan (`None`) atau dipilih warna kontras (karena background stage gelap, shadow warna **Acid Yellow `#FFE500`** atau **Hot Magenta `#FF3B7F`** di belakang border hitam/putih terlihat sangat keren saat live!).
- **Corner Sticker Tag (Opsional):** Label mini di sudut atas/bawah bingkai kamera, misal `[● LIVE]` atau `[@username]`.

### C. Preset Layout Kanvas untuk TikTok Live
```text
[1] LANDSCAPE FULL + FLOATING CAM        [2] PORTRAIT 9:16 SPLIT-SCREEN       [3] PORTRAIT FULL CROP + CAM
┌────────────────────────────────┐       ┌──────────────────┐                 ┌──────────────────┐
│                                │       │   GAME (16:9)    │                 │                  │
│          GAME 16:9             │       │  Pan / Zoomable  │                 │   GAME CROPPED   │
│                     ┌──────┐   │       ├──────────────────┤  <-- 3px black  │    (9:16 FULL)   │
│                     │ CAM  │   │       │                  │      divider    │         ┌──────┐ │
│                     └──────┘   │       │   FACECAM FULL   │                 │         │ CAM  │ │
└────────────────────────────────┘       │   (Draggable)    │                 │         └──────┘ │
                                         └──────────────────┘                 └──────────────────┘
```

### D. TikTok Live Safe-Area Guide (Mode Edit Saja)
Saat user menyentuh/menggeser kamera atau menekan tombol **Safe-Area**, muncul overlay garis putus-putus transparan di atas layar:
- **Zona Atas (~12% tinggi layar):** Area foto profil host, jumlah penonton, dan tombol tutup TikTok.
- **Zona Bawah (~32% tinggi layar):** Area kolom komentar live, banner gift, dan bar ketik chat.
- **Zona Kanan Bawah (~15% lebar layar):** Area tombol share, like, dan opsi TikTok.
- **Aturan Wajib:** Garis panduan ini **HARUS otomatis hilang** begitu user mengaktifkan **Clean Feed Mode**.

---

## 5. Arsitektur Layar (Screen Map)

### Layar 1 — Radar & Host Discovery (`Home`)
- **Header Neobrutalism:** Logo `AR // REMOTE` + badge jaringan aktif (`WIFI 5GHZ` atau `USB DIRECT`).
- **Tombol Hero Utama (Acid Yellow, full-width):** `[ ⊞ SCAN QR CODE ]` — cara tercepat konek ke laptop.
- **Daftar Perangkat Terdeteksi (mDNS):** Kartu `BrutalCard` untuk setiap laptop yang ditemukan, menampilkan:
  - Nama Host (`AR-HACKINTOSH`, `AR-CACHYOS`)
  - Badge OS berwarna (`MACOS` biru / `CACHYOS` mint / `WIN` kuning)
  - Status Pairing (`PAIRED` / `NEW`) + IP lokal monospace
  - Tombol `[ CONNECT → ]`
- **Footer Cepat:** Tombol `[ + MANUAL IP ]` dan `[ ⚙ SETTINGS ]`.

### Layar 2 — Live Stage (Streaming & Remote Canvas)
- **Viewport Utama:** Video stream layar laptop (fullscreen atau split 9:16) + layer Facecam Overlay di atasnya.
- **Top Floating Telemetry Strip (hilang saat Clean Mode):**
  - `[● 60 FPS]` `[18 ms]` `[5.2 Mbps]` `[ENC: SW]` `[CPU 12%]`
- **Bottom Collapsible Control Dock (hilang saat Clean Mode):**
  1. **Mode Lock Switch:** `[ 🔒 LOCKED ]` ↔ `[ 🖱 REMOTE ]`
  2. **Cam Studio:** Buka panel bentuk, border, shadow, flip, switch lensa, layout preset, dan Safe-Area Guide.
  3. **Audio Mixer:** Slider volume game, mute cepat, dan indikator status `ReplayKit Ready`.
  4. **Quality / Keyboard:** Saat `REMOTE MODE` muncul tombol Keyboard + Quick Keys (`Esc`, `Tab`, `Cmd/Super`, `Alt+Tab`); selain itu tombol atur FPS/resolusi.
  5. **Clean Mode (`👁`):** Sembunyikan seluruh HUD!
- **Cara Keluar dari Clean Feed Mode:**
  - *3-finger tap* di mana saja pada layar (atau *long-press* 1.5 detik di sudut kanan atas yang tidak mengganggu penonton), agar tidak ada tombol permanen yang bocor ke siaran TikTok!

### Layar 3 — Host Companion (CLI di Fase 1, Optional Mini-Window di Fase 3)
- **Fase 1 (CLI Terminal Neobrutalism-style ASCII):** Menampilkan kotak ASCII tegas berisi QR Code, 6-digit PIN, status izin macOS/Hyprland, encoder aktif (`VT-HW` / `SW-FAST`), serta bar statistik real-time (client connected, FPS, bitrate).
- **Fase 3 (Desktop Mini-UI):** Jendela kecil `360×520px` bergaya Neobrutalism di desktop (atau menu tray) berisi QR Code, pemilih monitor/window, status encoder, daftar device terpercaya, dan tombol merah besar `[ ■ STOP STREAM / KILL SWITCH ]`.
