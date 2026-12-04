# AR Remote Desktop — Aturan, Larangan Keras, Rekomendasi & Manajemen Risiko

Dokumen ini menetapkan **semua larangan keras (Don'ts)**, **rekomendasi teknis terbaik (Do's)**, standar keamanan & kode, matriks risiko, serta **aturan wajib update progres & pelaporan setiap fase**. Seluruh developer dan AI agent yang mengerjakan repositori ini **wajib mematuhi** isi dokumen ini.

---

## 1. Kewajiban Proses: Update Progres & Laporan Fase (WAJIB)

> [!CAUTION]
> **ATURAN KERAS PROSES KERJA:**
> 1. **Selalu Update [docs/PROGRESS.md](./PROGRESS.md):** Setiap selesai menyelesaikan satu task/sub-task, menemui blocker, atau melakukan perubahan ruang lingkup, **WAJIB** memperbarui checklist, tanggal, dan *Activity Log* di `docs/PROGRESS.md`.
> 2. **Wajib Tulis Report Setiap Selesai Fase:** Begitu seluruh deliverable pada Fase `N` selesai dan diverifikasi, **WAJIB** membuat file laporan lengkap di `docs/phases/FASE_<N>.md` (misal `docs/phases/FASE_0.md`, `docs/phases/FASE_1.md`, dst.) mengikuti format di [docs/phases/TEMPLATE_FASE.md](./phases/TEMPLATE_FASE.md).
> 3. **Dilarang Loncat Fase Tanpa Report:** **DILARANG KERAS** memulai coding Fase `N+1` sebelum:
>    - Checklist Fase `N` di `docs/PROGRESS.md` diperbarui, DAN
>    - File `docs/phases/FASE_<N>.md` selesai ditulis lengkap dengan bukti pengujian nyata.

---

## 2. Daftar Larangan Keras (Hard Prohibitions / Don'ts)

### A. Larangan Arsitektur & Performa Host (Laptop)
- ❌ **DILARANG menggunakan Electron, CEF, atau WebView berat untuk Host Daemon.** Target proyek ini adalah laptop yang tidak kuat untuk streaming; Host harus 100% Rust native yang hemat RAM & CPU.
- ❌ **DILARANG menggunakan protokol berbasis TCP/HTTP/MJPEG/VNC untuk streaming video game.** TCP menyebabkan *head-of-line blocking* dan latency tinggi saat terjadi packet loss di Wi-Fi. Wajib UDP (`WebRTC SRTP` atau custom `RTP/QUIC`).
- ❌ **DILARANG mem-blocking thread video/audio capture atau encoder dengan I/O jaringan atau logging sinkron.** Gunakan *bounded lock-free / async ring channel* (dengan strategi *drop-oldest frame* saat antrean penuh agar latency tetap rendah, tidak menumpuk delay!).
- ❌ **DILARANG melakukan konversi warna BGRA→NV12 di CPU secara paksa** apabila API capture sudah mendukung output NV12 native (`ScreenCaptureKit` dan `PipeWire`).
- ❌ **DILARANG mengasumsikan Hardware Encoder `VideoToolbox` di macOS Hackintosh pasti selalu berhasil.** Khususnya pada AMD Radeon RX Vega 8 (NootedRed), hardware encode sangat mungkin tidak tersedia. Wajib melakukan *1-frame probe* dan fallback otomatis ke software encoder.
- ❌ **DILARANG membiarkan software encoder memakai 100% core CPU tanpa batas.** Saat mode software fallback aktif, jumlah thread encoder **wajib dibatasi** (maks `min(4, cores/2)`) agar game tetap playable.
- ❌ **DILARANG memakai API X11 (`XShm`, `XTest`, `x11rb`) sebagai backend utama Linux.** Target Linux adalah **CachyOS + Hyprland (Wayland)** yang wajib memakai `xdg-desktop-portal-hyprland` + `PipeWire` + `libei`/`uinput`.

### B. Larangan iOS, Facecam & TikTok Live
- ❌ **DILARANG memakai `BackdropFilter`, frosted glass, atau efek blur berat di layar Live Stage.** Blur berat memicu GPU overheat dan thermal throttling di iPhone saat live streaming + ReplayKit berjalan bersamaan.
- ❌ **DILARANG merender kamera facecam pada resolusi 4K atau 1080p60.** Untuk overlay kotak/lingkaran facecam di layar HP, batasi capture kamera ke **`720p @ 30fps`** demi kestabilan termal dan baterai.
- ❌ **DILARANG mengatur `AVAudioSession` ke mode `.voiceChat` (earpiece) secara default di iOS.** Mode earpiece mengecilkan dan memono-kan suara game serta sering bentrok dengan ReplayKit Screen Broadcast.
- ❌ **DILARANG mengaktifkan `REMOTE MODE` (kirim klik ke laptop) sebagai mode default saat user menggeser-geser facecam.** Default saat baru terkoneksi harus `STREAM LOCK` untuk mencegah misclick fatal ke game di laptop.
- ❌ **DILARANG membiarkan tombol UI, telemetry HUD, atau TikTok Safe-Area Guide tetap tampil ketika `Clean Feed Mode` aktif.** Clean Feed Mode harus 100% bersih agar tidak ada UI app yang bocor ke layar penonton TikTok.

### C. Larangan Keamanan & Privasi
- ❌ **DILARANG membuka endpoint signaling/streaming LAN tanpa autentikasi (QR token / 6-digit PIN).** Wi-Fi lokal (rumah/kosan/publik) tidak boleh dianggap otomatis aman.
- ❌ **DILARANG mengirim stream video, audio, atau input mouse/keyboard dalam plaintext tanpa enkripsi.** Wajib DTLS-SRTP / TLS 1.3 meskipun di Wi-Fi lokal.
- ❌ **DILARANG menyimpan PIN/token pairing tanpa masa kedaluwarsa (expiry)** atau tanpa mekanisme *Revoke Paired Device*.
- ❌ **DILARANG melakukan mirroring secara diam-diam tanpa indikator jelas di sisi Host.** Host wajib menampilkan status aktif di terminal/tray dan menyediakan kill-switch instan.
- ❌ **DILARANG menjalankan Host daemon sebagai `root` / `sudo`** di Linux atau macOS. Untuk `/dev/uinput` di Linux, gunakan udev rule + grup `input` (bukan `sudo`).

### D. Larangan Engineering & Kualitas Kode
- ❌ **DILARANG menduplikasi logika protokol jaringan, pairing, atau enkripsi di Dart/Flutter.** Semua logika inti wajib hidup di workspace Rust (`crates/`) dan diakses lewat `flutter_rust_bridge`.
- ❌ **DILARANG memakai `.unwrap()` atau `.expect()` sembarangan pada runtime loop produksi Rust** (capture, codec, network, input). Satu frame rusak atau paket jaringan korup tidak boleh membuat daemon host crash saat sedang live!
- ❌ **DILARANG melakukan commit file rahasia, sertifikat pribadi, atau file build besar** (`target/`, `build/`, `.DS_Store`, `Pods/`).
- ❌ **DILARANG menggunakan dependency tidak terawat atau lisensi GPL ketat tanpa pertimbangan eksplisit** jika suatu saat aplikasi ingin didistribusikan ke App Store (perhatikan lisensi codec seperti `x264` GPL vs `OpenH264` BSD untuk distribusi publik).

---

## 3. Rekomendasi Teknis Terbaik (Best Practices / Do's)

### A. Rekomendasi Khusus Build Awal di macOS Hackintosh (Vega 8)
- ✅ **Gunakan `ScreenCaptureKit` secara langsung** (macOS 26.7.1 mendukung penuh video + audio sistem native tanpa perlu install BlackHole).
- ✅ **Prioritaskan resolusi `720p @ 30fps` atau `720p @ 60fps` sebagai preset default MVP** saat software fallback aktif di Hackintosh, baru naikkan ke `1080p60` saat hardware encode tersedia (seperti di dual-boot CachyOS nanti).
- ✅ **Gunakan strategi *Drop-Oldest Frame* di antrean capture→encoder (`capacity = 2`)** supaya jika encoder sempat telat 1 frame, frame lama langsung dibuang dan frame terbaru langsung diproses — menjaga latency tetap rendah.
- ✅ **Uji langsung dengan OpenH264 (lisensi BSD) atau FFmpeg/x264 ultrafast** untuk software fallback, dan benchmark beban CPU + latency pada game nyata sebelum lanjut ke Fase 2.

### B. Rekomendasi Khusus Dual-Boot CachyOS + Hyprland (Fase 2)
- ✅ **Manfaatkan hardware VA-API penuh pada AMD Radeon RX Vega 8** lewat PipeWire DMA-BUF → beban CPU di CachyOS bisa turun drastis dibanding software encoding!
- ✅ **Simpan `restore_token` dari `xdg-desktop-portal-hyprland`** agar kamu tidak perlu memilih ulang layar setiap kali menghubungkan iPhone.
- ✅ **Sediakan opsi *Per-Application Audio* di PipeWire** sehingga kamu bisa mengirim suara game saja tanpa suara notifikasi lain.

### C. Rekomendasi Khusus iPhone & TikTok Live
- ✅ **Gunakan Wi-Fi 5GHz** (pisah SSID 2.4GHz vs 5GHz di router jika memungkinkan) untuk stabilitas ping, dan gunakan **USB Tethering / kabel Lightning–USB-C** di Fase 3 untuk sesi live panjang (0 lag + baterai tetap penuh).
- ✅ **Gunakan desain Neobrutalism dengan `RepaintBoundary` terpisah** antara layer Video Game, layer Facecam Overlay, dan layer HUD/Kontrol di Flutter agar menggeser kamera tidak memicu rebuild widget video game.
- ✅ **Selalu aktifkan `Wakelock`** di iOS saat Live Stage terbuka agar layar iPhone tidak redup atau auto-lock di tengah siaran TikTok.
- ✅ **Gunakan *3-finger tap* (atau long-press sudut layar) untuk keluar dari Clean Feed Mode**, sehingga saat live berjalan tidak ada tombol melayang yang mengganggu penonton.

### D. Rekomendasi Engineering Rust & Flutter
- ✅ **Gunakan `tracing` + `tracing-subscriber`** di Rust untuk structured logging dengan level yang dapat diatur via `RUST_LOG` (sehingga gampang debugging frame drop, encode time, dan jitter).
- ✅ **Pisahkan trait & implementasi OS dengan `#[cfg(target_os = "...")]`** agar `cargo check` di macOS tidak rusak oleh kode Linux/Windows, dan sebaliknya.
- ✅ **Buat unit test & benchmark untuk `ar-protocol` dan `ar-codec`** (minimal tes round-trip serialisasi input event dan uji *1-frame encode* otomatis).
- ✅ **Gunakan `flutter_rust_bridge` v2** dengan tipe data sederhana (DTO terpisah untuk FFI) agar regenerasi binding cepat dan bersih.

---

## 4. Matriks Risiko Teknis & Mitigasi

| Risiko | Probabilitas | Dampak | Strategi Mitigasi |
| :--- | :---: | :---: | :--- |
| **VideoToolbox HW encode gagal di Hackintosh AMD Vega 8** | Tinggi | Tinggi | `EncoderProbe` 1-frame saat startup + fallback otomatis ke SW H.264 `ultrafast`/`zerolatency` thread-capped + badge status jelas. |
| **iOS ReplayKit bentrok audio/kamera dengan app** | Sedang | Tinggi | Konfigurasi eksplisit `AVAudioSession` (`.playAndRecord` + `.mixWithOthers` + `.defaultToSpeaker`) di native Swift + auto-recovery pada `interruptionNotification`. |
| **Thermal throttling iPhone saat live > 45 menit** | Sedang | Tinggi | Decode HW VideoToolbox, kamera dibatasi `720p30`, UI Neobrutalism 0-blur, `RepaintBoundary` terpisah, dan opsi mode kabel USB. |
| **Free Apple ID sideload expire tiap 7 hari** | Tinggi | Sedang | Dokumentasikan langkah re-sign cepat via Xcode atau AltStore/SideStore selama fase dev; pertimbangkan Apple Developer Account (\$99/tahun) jika rilis. |
| **DMA-BUF format/modifier mismatch di Hyprland** | Sedang | Sedang | Prioritaskan format `NV12`/`BGRx` dan sediakan jalur fallback PipeWire SHM buffer jika import DMA-BUF gagal. |
| **Router Wi-Fi memblokir multicast mDNS** | Rendah–Sedang | Rendah | Sediakan **QR Code Pairing** (langsung membawa IP lokal) + input **Manual IP** sebagai fallback utama. |
| **Lisensi codec saat distribusi App Store (GPL vs BSD)** | Rendah (MVP) | Sedang | Pisahkan backend encoder di balik trait `VideoEncoder`; gunakan OpenH264 (BSD) / native OS encoder (VT/VA-API/MF) untuk build distribusi publik. |

---

## 5. Checklist Pra-Mulai (Environment)

### macOS Hackintosh (Aktif Sekarang — Prioritas 1)
- [x] `macOS 26.7.1 (x86_64)` + `AMD Radeon RX Vega 8` terdeteksi.
- [x] `rustc`, `cargo`, `flutter`, `xcodebuild`, `pod` sudah terpasang.
- [ ] Verifikasi target Rust untuk iOS: `rustup target add aarch64-apple-ios aarch64-apple-ios-sim`.
- [ ] Pastikan `flutter doctor` bersih untuk target macOS & iOS.
- [ ] Aktifkan **Developer Mode** di iPhone (*Settings → Privacy & Security → Developer Mode*) dan pastikan iPhone terbaca di Xcode.
- [ ] Siapkan izin *Screen Recording* & *Accessibility* untuk terminal / `ar-host` di macOS System Settings.

### Linux CachyOS + Hyprland (Fase 2)
- [ ] Paket: `pipewire`, `wireplumber`, `xdg-desktop-portal`, `xdg-desktop-portal-hyprland`, `libva`, `libva-mesa-driver`, `rustup`, `clang`, `pkgconf`.
- [ ] Uji hardware encode GPU Vega 8 dengan `vainfo` (pastikan profil `VAProfileH264*` dengan `VAEntrypointEncSlice` tersedia).
- [ ] Tambahkan user ke grup `input` + udev rule `/dev/uinput` jika memakai fallback `uinput`.
