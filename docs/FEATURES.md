# AR Remote Desktop — Katalog Lengkap Fitur

Dokumen ini merinci **seluruh fitur** yang direncanakan untuk **AR Remote Desktop**, dikelompokkan berdasarkan domain fungsional lengkap dengan ID fitur, cakupan platform, tingkat prioritas, dan target fasenya.

**Keterangan Prioritas:**
- **`P0` (Must-Have MVP):** Wajib ada agar skenario utama (Hackintosh → iPhone → TikTok Live) berjalan mulus.
- **`P1` (Core Experience):** Sangat penting untuk kenyamanan harian, dual-boot CachyOS, dan remote desktop penuh.
- **`P2` (Pro & Expansion):** Fitur penyempurnaan streaming pro dan ekspansi seluruh platform.
- **`P3` (Future / Optional):** Fitur skala lanjut pasca rilis lokal v1.

---

## 1. Host Capture & Media Encoding (Laptop/PC)

| ID | Nama Fitur | Deskripsi Detail | Platform | Prioritas | Fase |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `F-01` | **macOS Screen & Audio Capture** | Capture layar penuh atau window game tertentu + audio sistem native via `ScreenCaptureKit` (tanpa driver virtual di macOS 13+). | macOS (Hackintosh) | `P0` | Fase 1 |
| `F-02` | **Encoder Probe & Auto-Fallback** | Uji otomatis hardware encoder (VideoToolbox/VA-API/NVENC) saat startup; jika gagal (kasus AMD APU Hackintosh), otomatis fallback ke software H.264 low-latency dengan batas thread CPU. | macOS, Linux, Win | `P0` | Fase 1 |
| `F-03` | **Dynamic Quality, Resolution & Live High Bitrate** | Pilihan resolusi (`720p`/`1080p`), FPS (`30`/`60`), dan **live bitrate `2.5–20 Mbps`** (kapasitas protokol hingga `30 Mbps`, update VideoToolbox `AverageBitRate` + `DataRateLimits` secara real-time tanpa putus koneksi dari Host GUI maupun langsung dari layar HP `SCREEN -> BITRATE STREAM`). | Semua Host & Client | `P0` | Fase 1 |
| `F-03B` | **Host-Side Viewport Zoom & Smooth Follow-Cursor** | Zoom tajam langsung di Host sebelum H.264 encode (`1.0×` – `4.0×` via hardware `SCStreamConfiguration.sourceRect` di macOS & crop-scale di Linux/Windows) dengan pelacakan kursor laptop halus otomatis (**Follow Cursor**), dikontrol dari **shortcut global laptop (`Ctrl +` / `Ctrl -` / `Ctrl 0` / `Ctrl+Opt/Alt+F`)**, tombol Host GUI, maupun langsung dari layar HP (`SCREEN -> HOST ZOOM`) dengan sinkronisasi badge real-time. | Semua Host & Client | `P0` | Fase 1 |
| `F-04` | **Linux Hyprland Wayland Capture** | Capture layar via `xdg-desktop-portal-hyprland` (`ashpd` + `restore_token` agar tidak popup berulang) dan PipeWire DMA-BUF zero-copy. | Linux (CachyOS) | `P1` | Fase 2 |
| `F-05` | **PipeWire System & Per-App Audio** | Capture audio sistem secara keseluruhan atau isolasi audio dari **aplikasi game tertentu saja** di PipeWire (notifikasi lain tidak bocor ke live). | Linux (CachyOS) | `P1` | Fase 2 |
| `F-06` | **VA-API & NVENC Hardware Encode** | Encoding video H.264/HEVC berbasis hardware GPU (`amdgpu` VA-API untuk Vega 8 di CachyOS, dan NVENC untuk NVIDIA) dengan CPU overhead < 5%. | Linux, Win | `P1` | Fase 2 |
| `F-07` | **Multi-Monitor & Window Selector** | Memilih monitor tertentu atau hanya jendela game spesifik yang di-mirror (mendukung multi-display). | Semua Host | `P1` | Fase 3 |
| `F-08` | **Windows DXGI & WASAPI Host** | Capture layar via DXGI Desktop Duplication, audio sistem via WASAPI Loopback, dan hardware encode NVENC/QSV/AMF. | Windows | `P2` | Fase 4 |

---

## 2. Jaringan Lokal, Discovery & Pairing

| ID | Nama Fitur | Deskripsi Detail | Platform | Prioritas | Fase |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `F-09` | **Local Wi-Fi Auto-Discovery (mDNS)** | Client otomatis mendeteksi laptop yang aktif di Wi-Fi lokal beserta nama perangkat dan badge OS (macOS / CachyOS / Windows) tanpa ketik IP manual. | Semua | `P0` | Fase 1 |
| `F-10` | **QR Code & 6-Digit PIN Pairing (Auto-Refresh)** | Host menampilkan QR Code vector + 6-digit PIN dengan **auto-refresh otomatis** (saat TTL habis atau setelah dipakai) + countdown real-time + tombol manual `↻ NEW QR / PIN` tanpa memutus client yang sudah streaming. | Semua | `P0` | Fase 1 |
| `F-11` | **Manual IP Connect & Saved Hosts** | Opsi ketik IP manual (jika mDNS diblokir router) serta daftar host tersimpan untuk *1-tap reconnect*. | Semua Client | `P0` | Fase 1 |
| `F-12` | **Auto-Reconnect & Packet Recovery** | Pemulihan otomatis saat Wi-Fi sesaat putus/berkedip + mekanisme PLI/keyframe request cepat agar layar tidak macet. | Semua | `P1` | Fase 1–2 |
| `F-13` | **USB Low-Latency Mode (Wired)** | Auto-deteksi antarmuka kabel USB (`iPhone Personal Hotspot USB 172.20.10.x`, `Android USB Tethering usb*/rndis*/192.168.42.x`, dan macOS direct `AppleUSBNCM 169.254.x.x`) dengan prioritas rute di atas Wi-Fi, mode **`AUTO (USB + WI-FI)`** & **`⚡ USB KABEL ONLY`**, hot-plug refresh QR otomatis, dan badge `⚡ USB` di Host & Client untuk latency < 10 ms & bitrate 12–20 Mbps sambil charging HP. | Semua Host & Client | `P1` | Fase 1–3 |
| `F-14` | **Internet Remote (STUN/TURN / Tailscale)** | Akses remote desktop dari luar jaringan lokal menggunakan relay TURN self-hosted atau integrasi IP virtual Tailscale/WireGuard. | Semua | `P3` | Fase 5 |

---

## 3. Facecam Overlay Studio & TikTok Live Integration

| ID | Nama Fitur | Deskripsi Detail | Platform | Prioritas | Fase |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `F-15` | **Live Facecam Overlay (Multi-Shape)** | Menampilkan kamera HP langsung di atas stream layar laptop dengan pilihan bentuk: **Circle**, **Brutal Square**, **Squircle/Rounded**, **Vertical Card (9:16)**, dan **Hexagon/Chamfered**. | iOS, Android | `P0` | Fase 1 |
| `F-16` | **Free Drag, Pinch-Resize & Slider Ukuran/Posisi** | Menggeser & resize kamera lewat drag/pinch langsung maupun **slider presisi (Webcam Size, Posisi X/Y) + 4 tombol snap sudut cepat** di `CAM STUDIO` (sheet setengah layar agar live preview tetap terlihat di layar HP kecil). | iOS, Android | `P0` | Fase 1 |
| `F-17` | **Neobrutalism Frame Customizer** | Kustomisasi frame facecam: ketebalan border (`0px` frameless, `3px`, `5px`), warna border, warna & arah *hard offset shadow*, serta label sudut opsional (misal `LIVE`, `CAM 01`, `@username`). | iOS, Android | `P0` | Fase 1 |
| `F-18` | **Kontrol Kamera Cepat, Flash LED & Remove Background (AI)** | Default **CAM OFF** saat baru konek, ganti kamera Depan/Belakang, Mirror Flip horizontal, kontrol **Flash/Torch LED belakang (+ slider kecerahan)**, dan **Remove Background on-device** (Apple Vision Neural Engine + Metal `FlutterTexture`: `CUTOUT` transparan langsung di atas game, `GREEN` chroma, `DARK`, `PAPER`, `YELLOW`, `MINT`). | iOS, Android | `P0` | Fase 1 |
| `F-19` | **Clean Feed Mode** | Menyembunyikan 100% tombol kontrol, toolbar, dan badge telemetry dengan 1 tap (atau gesture rahasia seperti *3-finger tap*) agar hasil broadcast TikTok bersih total. | Semua Client | `P0` | Fase 1 |
| `F-20` | **Split-Screen Canvas, Viewport & Rotasi** | 3 mode layout kanvas (`FLOATING`, `GAME ATAS` / Webcam bawah, `CAM ATAS` / Game bawah) lengkap dengan slider rasio split (`25%–75%`) + tukar posisi, pengaturan zoom/posisi/`FIT`/`FILL` independen untuk Screen Mirror maupun panel Webcam, **rotasi `0°/90°/180°/270°` per layer (Screen & Webcam)**, dan **kunci orientasi layar HP (`AUTO`/`PORTRAIT`/`LANDSCAPE`)**. | iOS, Android | `P1` | Fase 1 |
| `F-21` | **TikTok Live Safe-Area Guide** | Garis bantu transparan saat mode edit yang menandai area HUD TikTok (profil atas, kolom chat/gift bawah, tombol kanan) agar wajah & HUD game tidak tertutup. Otomatis hilang saat Clean Feed Mode. | iOS, Android | `P1` | Fase 3 |
| `F-22` | **Saved Studio Presets (Per-Game)** | Simpan, perbarui, hapus, dan muat konfigurasi lengkap (layout `FLOATING`/Split + rasio, rotasi Screen & Webcam, kunci orientasi HP, bentuk & posisi/ukuran webcam, **mode Remove Background**, **URL & posisi Live Chat overlay**, ukuran/posisi/fit Screen Mirror, border/divider, lensa, flash, Safe-Area, volume game & mic gain) secara persisten per game + auto-ingat sesi terakhir. | iOS, Android | `P1` | Fase 1 |
| `F-22B` | **Live Chat Overlay via Link Live** | Menampilkan komentar live langsung di Stage lewat link: pembaca native 0-API-key untuk **YouTube Live** & **Twitch**, serta **overlay `WKWebView` transparan native iOS** untuk **TikTok Live via Chat Widget URL** (TikFinity / StreamElements / Streamlabs / SocialStream) dengan kontrol posisi, ukuran, tembus sentuh, dan opsi `TAMPIL/SEMBUNYI DI CLEAN`. | iOS, Android | `P1` | Fase 1 |
| `F-23` | **Direct RTMP Broadcast** | Opsi broadcast langsung hasil composite (layar game + facecam + audio mix) ke server RTMP jika pengguna punya Stream Key. | iOS, Android | `P3` | Fase 5 |

---

## 4. Sistem Audio & Mixing

| ID | Nama Fitur | Deskripsi Detail | Platform | Prioritas | Fase |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `F-24` | **ReplayKit-Safe Audio Session (iOS)** | Konfigurasi `AVAudioSession` (`.playAndRecord` + `.mixWithOthers` + `.defaultToSpeaker` + `.allowBluetoothA2DP`) agar suara game & mic iPhone keduanya tertangkap bersih saat TikTok Screen Broadcast aktif. | iOS | `P0` | Fase 1 |
| `F-25` | **Quick Audio Mixer & Real-Time Mic VU Meter** | Slider terpisah untuk volume **Audio Game (dari laptop)**, tombol mute cepat, slider **iPhone Mic Gain (`AVAudioSession.setInputGain`)** dengan status jujur hardware/sistem, serta **Real-Time Mic Level / VU Meter** (18 segmen + indikator `dB`, aktif hanya saat Audio Mixer terbuka). | Semua Client | `P0` | Fase 1 |
| `F-26` | **Audio Interruption Auto-Recovery** | Pemulihan audio otomatis jika terjadi notifikasi panggilan, perpindahan headset Bluetooth/TWS, atau start/stop ReplayKit. | iOS, Android | `P1` | Fase 2 |

---

## 5. Kontrol Remote Desktop

| ID | Nama Fitur | Deskripsi Detail | Platform | Prioritas | Fase |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `F-27` | **Stream Lock vs Remote Mode Toggle** | Switch tegas antara `STREAM LOCK` (sentuhan hanya mengatur facecam, 0 risiko misclick ke game) dan `REMOTE MODE` (sentuhan mengontrol laptop). | iOS, Android | `P0` | Fase 1–2 |
| `F-28` | **Mouse Control (Touchpad & Direct Touch)** | Kontrol kursor laptop dari layar HP dengan mode trackpad (geser relatif + tap kiri + 2-finger tap kanan + 2-finger scroll) atau direct-touch (tap langsung di koordinat). | Semua | `P1` | Fase 2 |
| `F-29` | **Virtual Keyboard & OS Quick Keys** | Keyboard virtual untuk mengetik di laptop + baris tombol cepat Neobrutalism: `Esc`, `Tab`, `Alt+Tab`, `Cmd`/`Super`, `F11`, `Ctrl+C/V`, `Arrow Keys`. | iOS, Android | `P1` | Fase 2 |
| `F-30` | **Desktop-to-Desktop Full Control** | Kontrol penuh keyboard fisik, mouse presisi, dan sinkronisasi clipboard antar laptop/PC (macOS ↔ Linux ↔ Windows). | Desktop | `P2` | Fase 4 |

---

## 6. Telemetry, Host Companion & Keamanan

| ID | Nama Fitur | Deskripsi Detail | Platform | Prioritas | Fase |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `F-31` | **Real-Time Telemetry HUD** | Badge monospace ringkas (hanya muncul saat tidak Clean Mode): FPS stream, RTT ping (`ms`), bitrate (`Mbps`), CPU Host (`%`), dan status encoder (`HW` vs `SW`). | Semua Client | `P0` | Fase 1 |
| `F-32` | **Host CLI Daemon & Companion Mini-UI** | Daemon Rust ringan yang bisa dijalankan via terminal (dengan QR ASCII + log bersih) dan optional minimal tray/window bergaya Neobrutalism untuk ganti monitor & kill-switch instan. | Semua Host | `P0` (CLI) / `P2` (UI) | Fase 1 & 3 |
| `F-33` | **End-to-End LAN Encryption & Trust Store** | Enkripsi wajib DTLS-SRTP/TLS 1.3 di jaringan lokal, daftar perangkat terpercaya (paired devices), dan tombol *Revoke Device*. | Semua | `P0` | Fase 1 |
| `F-34` | **Active Mirroring Indicator & Instant Kill-Switch** | Indikator jelas di Host saat layar sedang di-mirror, hotkey darurat untuk memutus sesi + mematikan remote input seketika, serta auto-pause saat layar laptop terkunci. | Semua Host | `P1` | Fase 2–3 |
