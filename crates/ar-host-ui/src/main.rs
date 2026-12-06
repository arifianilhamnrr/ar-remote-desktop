//! Native Neobrutalism Host Companion GUI (`AR Remote Desktop Host.app`).
//!
//! 100% native Rust (`eframe`/`egui`) — zero Electron/WebView overhead.
//! Shares the exact `PairingBundle` (QR + 6-digit PIN + ephemeral token) with
//! `ar_host::run_with_bundle`, renders the QR directly with crisp vector rects
//! (immune to OpenGL texture quirks), shows live streaming telemetry, and
//! provides an instant Kill-Switch stop button.

use ar_host::config::HostConfig;
use ar_host::hotkeys::{install_global_hotkeys_with_kill_switch, GlobalHotkeyGuard};
use ar_host::{
    default_pairing_bundle_for_mode, input_control_permission, primary_usb_label,
    request_input_control_permission, request_screen_capture_permission,
    screen_capture_permission, HostRuntimeControls, HostStatus, LinkMode, PairingBundle,
    SharedViewport,
};
use eframe::egui;
use qrcode::{Color, QrCode};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::watch;

// Neobrutalism palette (docs/DESIGN.md)
const BG_PAPER: egui::Color32 = egui::Color32::from_rgb(255, 253, 245); // #FFFDF5
const BG_ALT: egui::Color32 = egui::Color32::from_rgb(243, 239, 224); // #F3EFE0
const INK_BLACK: egui::Color32 = egui::Color32::from_rgb(10, 10, 10); // #0A0A0A
const ACCENT_YELLOW: egui::Color32 = egui::Color32::from_rgb(255, 229, 0); // #FFE500
const ACCENT_MAGENTA: egui::Color32 = egui::Color32::from_rgb(255, 59, 127); // #FF3B7F
const ACCENT_MINT: egui::Color32 = egui::Color32::from_rgb(0, 229, 153); // #00E599
const ACCENT_BLUE: egui::Color32 = egui::Color32::from_rgb(77, 150, 255); // #4D96FF
const ACCENT_ORANGE: egui::Color32 = egui::Color32::from_rgb(255, 122, 0); // #FF7A00

struct QrMatrix {
    modules: usize,
    dark: Vec<bool>,
}

impl QrMatrix {
    fn from_uri(uri: &str) -> Option<Self> {
        let code = QrCode::new(uri).ok()?;
        let modules = code.width();
        let dark = code
            .to_colors()
            .into_iter()
            .map(|c| c == Color::Dark)
            .collect();
        Some(Self { modules, dark })
    }
}

struct HostApp {
    running: bool,
    bundle: Option<PairingBundle>,
    qr: Option<QrMatrix>,
    shutdown_tx: Option<watch::Sender<bool>>,
    refresh_tx: Option<watch::Sender<u64>>,
    refresh_seq: u64,
    status_rx: Option<watch::Receiver<HostStatus>>,
    last_status: HostStatus,
    viewport: SharedViewport,
    hotkey_guard: GlobalHotkeyGuard,
    live_bitrate_kbps: Arc<AtomicU32>,
    remote_input_enabled: Arc<AtomicBool>,
    permanent_password: Arc<std::sync::Mutex<Option<String>>>,
    password_enabled: bool,
    password_input: String,
    password_visible: bool,
    password_feedback: Option<String>,
    last_usb_poll: Instant,
    res_1080p: bool,
    fps_60: bool,
    bitrate_kbps: u32,
    link_mode: LinkMode,
}

impl Default for HostApp {
    fn default() -> Self {
        let initial_bitrate = 4_000;
        let saved_cfg = HostConfig::load_or_default();
        let saved_pw = saved_cfg.normalized_password();
        let password_enabled = saved_pw.is_some();
        let password_input = saved_pw
            .clone()
            .unwrap_or_else(|| ar_host::config::DEFAULT_ACCESS_PASSWORD.to_owned());
        let permanent_password = Arc::new(std::sync::Mutex::new(saved_pw));
        let viewport = SharedViewport::new();
        let remote_input_enabled = Arc::new(AtomicBool::new(true));
        // Register OS-native global hotkeys on the main AppKit thread so `Ctrl +`,
        // `Ctrl -`, `Ctrl 0`, `Ctrl+Opt+F`, and Kill-Switch `Ctrl+Shift+Opt+K` work
        // even when minimized to Dock!
        let hotkey_guard = install_global_hotkeys_with_kill_switch(
            viewport.clone(),
            Some(remote_input_enabled.clone()),
        );
        Self {
            running: false,
            bundle: None,
            qr: None,
            shutdown_tx: None,
            refresh_tx: None,
            refresh_seq: 0,
            status_rx: None,
            last_status: HostStatus::default(),
            viewport,
            hotkey_guard,
            live_bitrate_kbps: Arc::new(AtomicU32::new(initial_bitrate)),
            remote_input_enabled,
            permanent_password,
            password_enabled,
            password_input,
            password_visible: false,
            password_feedback: None,
            last_usb_poll: Instant::now(),
            res_1080p: false,
            fps_60: true,
            bitrate_kbps: initial_bitrate,
            link_mode: LinkMode::Auto,
        }
    }
}

impl HostApp {
    fn apply_and_save_password(&mut self) {
        let trimmed = self.password_input.trim().to_owned();
        if self.password_enabled && trimmed.len() < 4 {
            self.password_feedback = Some("Minimal 4 karakter untuk password tetap.".to_owned());
            return;
        }
        let next = if self.password_enabled {
            Some(trimmed.clone())
        } else {
            None
        };
        if let Ok(mut guard) = self.permanent_password.lock() {
            *guard = next.clone();
        }
        let mut cfg = HostConfig::load_or_default();
        cfg.access_password = next.clone();
        match cfg.save_default() {
            Ok(()) => {
                self.password_feedback = Some(if next.is_some() {
                    "Password tetap tersimpan & langsung aktif!".to_owned()
                } else {
                    "Password tetap dimatikan (hanya QR / PIN 6-digit).".to_owned()
                });
            }
            Err(err) => {
                self.password_feedback = Some(format!("Aktif (gagal simpan file: {err})"));
            }
        }
    }

    fn start_host(&mut self) {
        let mut config = HostConfig::load_or_default();
        config.access_password = if self.password_enabled {
            let t = self.password_input.trim();
            if t.len() >= 4 {
                Some(t.to_owned())
            } else {
                None
            }
        } else {
            None
        };
        if self.res_1080p {
            config.quality.width = 1920;
            config.quality.height = 1080;
        } else {
            config.quality.width = 1280;
            config.quality.height = 720;
        }
        config.quality.fps = if self.fps_60 { 60 } else { 30 };
        config.quality.video_bitrate_kbps = self.bitrate_kbps;
        self.live_bitrate_kbps
            .store(self.bitrate_kbps, Ordering::Release);

        let link_mode = self.link_mode;
        let bundle = default_pairing_bundle_for_mode(&config, link_mode);
        self.qr = QrMatrix::from_uri(&bundle.qr.to_uri());
        self.bundle = Some(bundle.clone());
        self.running = true;

        let (shutdown_tx, shutdown_rx) = watch::channel(false);
        let (refresh_tx, refresh_rx) = watch::channel(0u64);
        let vp_snap = self.viewport.snapshot();
        let (status_tx, status_rx) = watch::channel(HostStatus {
            running: true,
            screen_permission: screen_capture_permission(),
            bitrate_kbps: self.bitrate_kbps,
            zoom: vp_snap.zoom,
            follow_cursor: vp_snap.follow_cursor,
            link_mode,
            usb_link: primary_usb_label(),
            active_pairing: Some(bundle.clone()),
            last_event: "Starting mDNS + signaling + WebRTC...".to_owned(),
            ..HostStatus::default()
        });
        self.shutdown_tx = Some(shutdown_tx);
        self.refresh_tx = Some(refresh_tx);
        self.refresh_seq = 0;
        self.status_rx = Some(status_rx);

        let controls = HostRuntimeControls {
            viewport: self.viewport.clone(),
            bitrate_kbps: self.live_bitrate_kbps.clone(),
            link_mode,
            remote_input_enabled: self.remote_input_enabled.clone(),
            permanent_password: self.permanent_password.clone(),
        };
        std::thread::spawn(move || {
            match tokio::runtime::Builder::new_multi_thread()
                .enable_all()
                .build()
            {
                Ok(runtime) => {
                    if let Err(error) = runtime.block_on(ar_host::run_with_session_controls(
                        config,
                        bundle,
                        controls,
                        shutdown_rx,
                        refresh_rx,
                        status_tx.clone(),
                    )) {
                        eprintln!("[ar-host-ui] {error}");
                        status_tx.send_modify(|s| {
                            s.running = false;
                            s.last_event = format!("Host error: {error}");
                        });
                    }
                }
                Err(error) => {
                    eprintln!("[ar-host-ui] runtime: {error}");
                    status_tx.send_modify(|s| {
                        s.running = false;
                        s.last_event = format!("Runtime error: {error}");
                    });
                }
            }
        });
    }

    fn request_qr_refresh(&mut self) {
        if let Some(tx) = &self.refresh_tx {
            self.refresh_seq = self.refresh_seq.wrapping_add(1);
            let _ = tx.send(self.refresh_seq);
        }
    }

    fn stop_host(&mut self) {
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(true);
        }
        self.refresh_tx = None;
        self.running = false;
        self.bundle = None;
        self.qr = None;
        self.last_status.running = false;
        self.last_status.client_connected = false;
        self.last_status.active_pairing = None;
        self.last_status.last_event = "Stopped via Kill-Switch".to_owned();
    }
}

impl Drop for HostApp {
    fn drop(&mut self) {
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(true);
        }
    }
}

/// Paint QR code directly as crisp vector rectangles (zero GPU texture upload).
fn paint_qr(ui: &mut egui::Ui, matrix: &QrMatrix, display_side: f32) {
    let quiet = 4usize;
    let total_modules = matrix.modules + quiet * 2;
    let cell = (display_side / total_modules as f32).floor().max(2.0);
    let exact_side = cell * total_modules as f32;
    let (rect, _response) =
        ui.allocate_exact_size(egui::vec2(exact_side, exact_side), egui::Sense::hover());
    let painter = ui.painter();
    painter.rect_filled(rect, 0.0, egui::Color32::WHITE);
    for y in 0..matrix.modules {
        for x in 0..matrix.modules {
            if !matrix.dark[y * matrix.modules + x] {
                continue;
            }
            let min = egui::pos2(
                rect.min.x + (x + quiet) as f32 * cell,
                rect.min.y + (y + quiet) as f32 * cell,
            );
            let cell_rect = egui::Rect::from_min_size(min, egui::vec2(cell, cell));
            painter.rect_filled(cell_rect, 0.0, INK_BLACK);
        }
    }
}

fn brutal_card(ui: &mut egui::Ui, fill: egui::Color32, add_contents: impl FnOnce(&mut egui::Ui)) {
    egui::Frame::new()
        .fill(fill)
        .stroke(egui::Stroke::new(3.0_f32, INK_BLACK))
        .corner_radius(egui::CornerRadius::same(4))
        .shadow(egui::Shadow {
            offset: [4, 4],
            blur: 0,
            spread: 0,
            color: INK_BLACK,
        })
        .inner_margin(egui::Margin::same(14))
        .show(ui, |ui| {
            ui.set_min_width((ui.available_width() - 6.0).max(0.0));
            add_contents(ui);
        });
}

fn brutal_badge(ui: &mut egui::Ui, text: &str, fill: egui::Color32) {
    egui::Frame::new()
        .fill(fill)
        .stroke(egui::Stroke::new(2.0_f32, INK_BLACK))
        .corner_radius(egui::CornerRadius::same(2))
        .inner_margin(egui::Margin::symmetric(8, 3))
        .show(ui, |ui| {
            ui.label(
                egui::RichText::new(text)
                    .strong()
                    .monospace()
                    .size(11.5)
                    .color(INK_BLACK),
            );
        });
}

fn brutal_button(ui: &mut egui::Ui, label: &str, fill: egui::Color32) -> egui::Response {
    let btn = egui::Button::new(
        egui::RichText::new(label)
            .strong()
            .size(14.5)
            .color(INK_BLACK),
    )
    .fill(fill)
    .stroke(egui::Stroke::new(3.0_f32, INK_BLACK))
    .corner_radius(egui::CornerRadius::same(4))
    .min_size(egui::vec2((ui.available_width() - 4.0).max(0.0), 42.0));
    ui.add(btn)
}

fn brutal_mini_button(ui: &mut egui::Ui, label: &str, fill: egui::Color32) -> egui::Response {
    let btn = egui::Button::new(
        egui::RichText::new(label)
            .strong()
            .monospace()
            .size(12.5)
            .color(INK_BLACK),
    )
    .fill(fill)
    .stroke(egui::Stroke::new(2.5_f32, INK_BLACK))
    .corner_radius(egui::CornerRadius::same(3))
    .min_size(egui::vec2(64.0, 32.0));
    ui.add(btn)
}

impl eframe::App for HostApp {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        if let Some(rx) = &self.status_rx {
            self.last_status = rx.borrow().clone();
            self.bitrate_kbps = self.live_bitrate_kbps.load(Ordering::Acquire);
            if self.running && !self.last_status.running {
                self.running = false;
            }
            if let Some(latest) = &self.last_status.active_pairing {
                let changed = self
                    .bundle
                    .as_ref()
                    .map(|b| b.session.token != latest.session.token)
                    .unwrap_or(true);
                if changed {
                    self.qr = QrMatrix::from_uri(&latest.qr.to_uri());
                    self.bundle = Some(latest.clone());
                }
            }
        } else if self.last_usb_poll.elapsed() >= Duration::from_secs(2) {
            self.last_usb_poll = Instant::now();
            self.last_status.usb_link = primary_usb_label();
            self.last_status.input_permission = input_control_permission();
            self.last_status.screen_permission = screen_capture_permission();
        }
        self.last_status.remote_input_enabled = self.remote_input_enabled.load(Ordering::Acquire);
        ctx.request_repaint_after(Duration::from_millis(150));

        // In-window egui shortcuts serve as fallback on Linux or when native
        // system-wide hotkeys are unavailable; skip when OS global hotkeys are
        // already registered to prevent double-stepping zoom.
        let use_egui_shortcuts = !self.hotkey_guard.is_active()
            && (!self.running || !cfg!(target_os = "windows"));
        if use_egui_shortcuts {
            ctx.input(|i| {
                let ctrl = i.modifiers.ctrl && !i.modifiers.mac_cmd;
                if ctrl && i.modifiers.alt && i.key_pressed(egui::Key::F) {
                    self.viewport.toggle_follow();
                } else if ctrl && !i.modifiers.alt {
                    if i.key_pressed(egui::Key::Plus) || i.key_pressed(egui::Key::Equals) {
                        self.viewport.zoom_in();
                    } else if i.key_pressed(egui::Key::Minus) {
                        self.viewport.zoom_out();
                    } else if i.key_pressed(egui::Key::Num0) {
                        self.viewport.reset();
                    }
                }
            });
        }

        let mut visuals = egui::Visuals::light();
        visuals.panel_fill = BG_PAPER;
        visuals.window_fill = BG_PAPER;
        visuals.override_text_color = Some(INK_BLACK);
        ctx.set_visuals(visuals);

        egui::CentralPanel::default()
            .frame(egui::Frame::new().fill(BG_PAPER).inner_margin(egui::Margin::same(18)))
            .show(ctx, |ui| {
                egui::ScrollArea::vertical().show(ui, |ui| {
                    // Header
                    ui.horizontal(|ui| {
                        ui.label(
                            egui::RichText::new("AR // HOST")
                                .strong()
                                .size(24.0)
                                .color(INK_BLACK),
                        );
                        brutal_badge(ui, concat!("v", env!("CARGO_PKG_VERSION")), BG_ALT);
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            let (badge_txt, badge_col) = if self.last_status.client_connected {
                                ("● STREAMING", ACCENT_MINT)
                            } else if self.running {
                                ("● WAITING CLIENT", ACCENT_YELLOW)
                            } else {
                                ("○ IDLE", BG_ALT)
                            };
                            brutal_badge(ui, badge_txt, badge_col);
                        });
                    });

                    ui.add_space(10.0);

                    // Screen Recording TCC permission alert (macOS)
                    if !self.last_status.screen_permission {
                        brutal_card(ui, ACCENT_ORANGE, |ui| {
                            ui.label(
                                egui::RichText::new("IZIN SCREEN RECORDING BELUM AKTIF!")
                                    .strong()
                                    .size(13.0)
                                    .color(INK_BLACK),
                            );
                            ui.add_space(4.0);
                            ui.label(
                                egui::RichText::new(
                                    "Aktifkan AR Remote Desktop Host di System Settings -> Privacy & Security -> Screen & System Audio Recording, lalu buka ulang app ini.",
                                )
                                .size(11.5)
                                .color(INK_BLACK),
                            );
                            ui.add_space(8.0);
                            if brutal_button(ui, "BUKA IZIN SCREEN RECORDING", ACCENT_YELLOW)
                                .clicked()
                            {
                                let _ = request_screen_capture_permission();
                                let _ = std::process::Command::new("open")
                                    .arg("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                                    .spawn();
                            }
                        });
                        ui.add_space(12.0);
                    }

                    // Accessibility TCC permission alert for Remote Mouse & Keyboard (macOS)
                    if !self.last_status.input_permission {
                        brutal_card(ui, ACCENT_YELLOW, |ui| {
                            ui.label(
                                egui::RichText::new(if cfg!(target_os = "macos") {
                                    "IZIN ACCESSIBILITY BELUM AKTIF (REMOTE MOUSE & KEYBOARD)"
                                } else {
                                    "AKSES INPUT REMOTE BELUM AKTIF (/dev/uinput)"
                                })
                                .strong()
                                .size(12.5)
                                .color(INK_BLACK),
                            );
                            ui.add_space(4.0);
                            ui.label(
                                egui::RichText::new(if cfg!(target_os = "macos") {
                                    "Aktifkan AR Remote Desktop Host di System Settings -> Privacy & Security -> Accessibility agar HP bisa menggerakkan mouse, klik, dan mengetik di Mac."
                                } else {
                                    "Tambahkan user ke grup `input` atau pasang udev rule `/dev/uinput` untuk remote mouse & keyboard di Hyprland/Linux."
                                })
                                .size(11.0)
                                .color(INK_BLACK),
                            );
                            if cfg!(target_os = "macos") {
                                ui.add_space(8.0);
                                if brutal_button(ui, "BUKA IZIN ACCESSIBILITY", ACCENT_MINT)
                                    .clicked()
                                {
                                    let _ = request_input_control_permission();
                                    let _ = std::process::Command::new("open")
                                        .arg("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                                        .spawn();
                                }
                            }
                        });
                        ui.add_space(12.0);
                    }

                    // Start / Kill-Switch controls
                    if !self.running {
                        ui.horizontal_wrapped(|ui| {
                            ui.label(egui::RichText::new("VIDEO:").strong().monospace());
                            if ui
                                .selectable_label(
                                    !self.res_1080p,
                                    egui::RichText::new("720p").strong(),
                                )
                                .clicked()
                            {
                                self.res_1080p = false;
                            }
                            if ui
                                .selectable_label(
                                    self.res_1080p,
                                    egui::RichText::new("1080p").strong(),
                                )
                                .clicked()
                            {
                                self.res_1080p = true;
                            }
                            ui.separator();
                            if ui
                                .selectable_label(
                                    !self.fps_60,
                                    egui::RichText::new("30 FPS").strong(),
                                )
                                .clicked()
                            {
                                self.fps_60 = false;
                            }
                            if ui
                                .selectable_label(
                                    self.fps_60,
                                    egui::RichText::new("60 FPS").strong(),
                                )
                                .clicked()
                            {
                                self.fps_60 = true;
                            }
                        });
                        ui.add_space(4.0);
                        ui.horizontal_wrapped(|ui| {
                            ui.label(egui::RichText::new("KONEKSI:").strong().monospace());
                            if ui
                                .selectable_label(
                                    self.link_mode == LinkMode::Auto,
                                    egui::RichText::new("AUTO (USB + WI-FI)").strong(),
                                )
                                .clicked()
                            {
                                self.link_mode = LinkMode::Auto;
                            }
                            if ui
                                .selectable_label(
                                    self.link_mode == LinkMode::UsbOnly,
                                    egui::RichText::new("⚡ USB KABEL ONLY").strong(),
                                )
                                .clicked()
                            {
                                self.link_mode = LinkMode::UsbOnly;
                            }
                        });
                        ui.add_space(4.0);
                    }

                    // Live Bitrate selector (works both before start AND live while streaming!)
                    ui.horizontal_wrapped(|ui| {
                        ui.label(
                            egui::RichText::new(if self.running {
                                "BITRATE LIVE:"
                            } else {
                                "BITRATE:"
                            })
                            .strong()
                            .monospace(),
                        );
                        for (kbps, label) in [
                            (2_500u32, "2.5M"),
                            (4_000u32, "4M"),
                            (6_000u32, "6M"),
                            (8_000u32, "8M"),
                            (12_000u32, "12M"),
                            (16_000u32, "16M"),
                            (20_000u32, "20M"),
                        ] {
                            let selected = self.bitrate_kbps == kbps;
                            if ui
                                .selectable_label(selected, egui::RichText::new(label).strong())
                                .clicked()
                            {
                                self.bitrate_kbps = kbps;
                                self.live_bitrate_kbps.store(kbps, Ordering::Release);
                            }
                        }
                    });
                    ui.add_space(8.0);

                    if !self.running {
                        if brutal_button(ui, "▶ START HOST (H.264 + OPUS)", ACCENT_YELLOW).clicked()
                        {
                            self.start_host();
                        }
                    } else if brutal_button(ui, "■ STOP HOST / KILL SWITCH", ACCENT_MAGENTA)
                        .clicked()
                    {
                        self.stop_host();
                    }

                    ui.add_space(12.0);

                    // Live Telemetry Card
                    brutal_card(ui, egui::Color32::WHITE, |ui| {
                        ui.horizontal_wrapped(|ui| {
                            brutal_badge(
                                ui,
                                &format!("{}:{}", self.last_status.lan_ip, self.last_status.port),
                                ACCENT_BLUE,
                            );
                            brutal_badge(
                                ui,
                                self.last_status.encoder_mode.badge(),
                                if self.last_status.encoder_mode.is_hardware() {
                                    ACCENT_MINT
                                } else {
                                    ACCENT_YELLOW
                                },
                            );
                            brutal_badge(
                                ui,
                                &format!("{:.0} FPS", self.last_status.encode_fps),
                                ACCENT_MINT,
                            );
                            brutal_badge(
                                ui,
                                &format!("{:.1} MS", self.last_status.encode_time_ms),
                                BG_ALT,
                            );
                            brutal_badge(
                                ui,
                                &format!("{:.1} MBPS", self.bitrate_kbps as f32 / 1000.0),
                                ACCENT_YELLOW,
                            );
                            if let Some(usb) = &self.last_status.usb_link {
                                brutal_badge(ui, &format!("⚡ {usb}"), ACCENT_MINT);
                            }
                            brutal_badge(
                                ui,
                                if self.last_status.audio_muted {
                                    "AUDIO MUTED"
                                } else {
                                    "OPUS STEREO"
                                },
                                if self.last_status.audio_muted {
                                    ACCENT_ORANGE
                                } else {
                                    ACCENT_MINT
                                },
                            );
                        });
                        ui.add_space(6.0);
                        ui.label(
                            egui::RichText::new(&self.last_status.last_event)
                                .monospace()
                                .size(11.5)
                                .color(INK_BLACK),
                        );
                        ui.add_space(4.0);
                        ui.label(
                            egui::RichText::new(
                                "Mode Kabel USB: colok HP -> nyalakan Personal Hotspot (iPhone: USB Only) / USB Tethering (Android) untuk 12-20 Mbps latency <10ms.",
                            )
                            .size(10.0)
                            .color(INK_BLACK),
                        );
                    });

                    ui.add_space(12.0);

                    // Host Viewport Zoom & Follow-Cursor Card
                    let vp = self.viewport.snapshot();
                    brutal_card(ui, BG_ALT, |ui| {
                        ui.horizontal_wrapped(|ui| {
                            ui.label(
                                egui::RichText::new("ZOOM & FOLLOW CURSOR")
                                    .strong()
                                    .size(13.0)
                                    .color(INK_BLACK),
                            );
                            brutal_badge(
                                ui,
                                &format!("ZOOM: {:.2}×", vp.zoom),
                                if vp.zoom > 1.001 {
                                    ACCENT_YELLOW
                                } else {
                                    egui::Color32::WHITE
                                },
                            );
                            brutal_badge(
                                ui,
                                if vp.follow_cursor {
                                    "FOLLOW: ON"
                                } else {
                                    "FOLLOW: OFF"
                                },
                                if vp.follow_cursor {
                                    ACCENT_MINT
                                } else {
                                    ACCENT_ORANGE
                                },
                            );
                        });
                        ui.add_space(8.0);
                        ui.horizontal_wrapped(|ui| {
                            if brutal_mini_button(ui, "− OUT", egui::Color32::WHITE).clicked() {
                                self.viewport.zoom_out();
                            }
                            if brutal_mini_button(ui, "1.0×", ACCENT_BLUE).clicked() {
                                self.viewport.reset();
                            }
                            if brutal_mini_button(ui, "+ IN", ACCENT_YELLOW).clicked() {
                                self.viewport.zoom_in();
                            }
                            if brutal_mini_button(
                                ui,
                                if vp.follow_cursor {
                                    "FOLLOW: ON"
                                } else {
                                    "FOLLOW: OFF"
                                },
                                if vp.follow_cursor {
                                    ACCENT_MINT
                                } else {
                                    ACCENT_ORANGE
                                },
                            )
                            .clicked()
                            {
                                self.viewport.toggle_follow();
                            }
                        });
                        ui.add_space(6.0);
                        ui.label(
                            egui::RichText::new(if self.hotkey_guard.is_active() || cfg!(target_os = "windows") {
                                "Shortcut Global (aktif meski di-minimize): Ctrl + (Zoom In) • Ctrl - (Zoom Out) • Ctrl 0 (Reset) • Ctrl+Opt/Alt+F (Follow)"
                            } else {
                                "Shortcut laptop: Ctrl + (Zoom In) • Ctrl - (Zoom Out) • Ctrl 0 (Reset) • Ctrl+Opt/Alt+F (Follow)"
                            })
                            .monospace()
                            .size(10.0)
                            .color(INK_BLACK),
                        );
                    });

                    ui.add_space(12.0);

                    // Remote Desktop Input Control & Instant Kill-Switch Card (Fase 2, F-27..F-34)
                    let inp_enabled = self.remote_input_enabled.load(Ordering::Acquire);
                    let inp_perm = self.last_status.input_permission;
                    let inp_events = self.last_status.remote_input_events;
                    brutal_card(ui, egui::Color32::WHITE, |ui| {
                        ui.horizontal_wrapped(|ui| {
                            ui.label(
                                egui::RichText::new("REMOTE MOUSE & KEYBOARD")
                                    .strong()
                                    .size(13.0)
                                    .color(INK_BLACK),
                            );
                            brutal_badge(
                                ui,
                                if inp_enabled {
                                    "INPUT: ON"
                                } else {
                                    "INPUT: BLOCKED"
                                },
                                if inp_enabled {
                                    ACCENT_MINT
                                } else {
                                    ACCENT_MAGENTA
                                },
                            );
                            brutal_badge(
                                ui,
                                if inp_perm {
                                    "IZIN: OK"
                                } else {
                                    "IZIN: OFF"
                                },
                                if inp_perm {
                                    ACCENT_MINT
                                } else {
                                    ACCENT_ORANGE
                                },
                            );
                            if inp_events > 0 {
                                brutal_badge(
                                    ui,
                                    &format!("🖱 {inp_events} EV"),
                                    ACCENT_YELLOW,
                                );
                            }
                        });
                        ui.add_space(8.0);
                        let toggle_label = if inp_enabled {
                            "🔒 BLOKIR INPUT REMOTE SEMENTARA"
                        } else {
                            "▶ AKTIFKAN KEMBALI INPUT REMOTE"
                        };
                        let toggle_fill = if inp_enabled {
                            ACCENT_ORANGE
                        } else {
                            ACCENT_MINT
                        };
                        if brutal_button(ui, toggle_label, toggle_fill).clicked() {
                            self.remote_input_enabled
                                .store(!inp_enabled, Ordering::Release);
                        }
                        ui.add_space(4.0);
                        ui.label(
                            egui::RichText::new(
                                "Darurat Kill-Switch Input (global): Ctrl+Shift+Opt+K • Klik/drag/scroll/keyboard dari HP aktif saat mode REMOTE di HP menyala.",
                            )
                            .monospace()
                            .size(9.8)
                            .color(INK_BLACK),
                        );
                    });

                    ui.add_space(12.0);

                    // Permanent Unattended-Access Password Card (default: 2743426)
                    brutal_card(ui, BG_ALT, |ui| {
                        ui.horizontal_wrapped(|ui| {
                            ui.label(
                                egui::RichText::new("PASSWORD TETAP (UNATTENDED)")
                                    .strong()
                                    .size(13.0)
                                    .color(INK_BLACK),
                            );
                            brutal_badge(
                                ui,
                                if self.password_enabled {
                                    "AKTIF"
                                } else {
                                    "NONAKTIF"
                                },
                                if self.password_enabled {
                                    ACCENT_MINT
                                } else {
                                    ACCENT_ORANGE
                                },
                            );
                        });
                        ui.add_space(6.0);
                        ui.horizontal(|ui| {
                            let edit = egui::TextEdit::singleline(&mut self.password_input)
                                .password(!self.password_visible)
                                .desired_width(185.0)
                                .hint_text("Min 4 karakter...");
                            ui.add(edit);
                            if brutal_mini_button(
                                ui,
                                if self.password_visible { "HIDE" } else { "SHOW" },
                                egui::Color32::WHITE,
                            )
                            .clicked()
                            {
                                self.password_visible = !self.password_visible;
                            }
                            if brutal_mini_button(ui, "SIMPAN", ACCENT_YELLOW).clicked() {
                                self.password_enabled = true;
                                self.apply_and_save_password();
                            }
                            if brutal_mini_button(
                                ui,
                                if self.password_enabled { "OFF" } else { "ON" },
                                if self.password_enabled {
                                    ACCENT_ORANGE
                                } else {
                                    ACCENT_MINT
                                },
                            )
                            .clicked()
                            {
                                self.password_enabled = !self.password_enabled;
                                self.apply_and_save_password();
                            }
                        });
                        if let Some(msg) = &self.password_feedback {
                            ui.add_space(4.0);
                            ui.label(
                                egui::RichText::new(msg)
                                    .strong()
                                    .monospace()
                                    .size(10.5)
                                    .color(INK_BLACK),
                            );
                        }
                        ui.add_space(4.0);
                        ui.label(
                            egui::RichText::new(
                                "Connect langsung dari HP kapan saja tanpa perlu baca PIN/QR layar laptop (default: 2743426). QR & PIN 6-digit tetap bisa dipakai.",
                            )
                            .size(10.0)
                            .color(INK_BLACK),
                        );
                    });

                    // Synchronized Auto-Refreshing Vector QR + PIN Card
                    let mut trigger_refresh = false;
                    if let Some(bundle) = &self.bundle {
                        let rem_secs = bundle.remaining_secs();
                        ui.add_space(14.0);
                        brutal_card(ui, egui::Color32::WHITE, |ui| {
                            ui.vertical_centered(|ui| {
                                if let Some(matrix) = &self.qr {
                                    paint_qr(ui, matrix, 236.0);
                                }
                                ui.add_space(10.0);
                                ui.horizontal(|ui| {
                                    brutal_badge(
                                        ui,
                                        &format!("PIN: {}", bundle.session.pin),
                                        ACCENT_YELLOW,
                                    );
                                    brutal_badge(
                                        ui,
                                        &format!("AUTO-REFRESH: {rem_secs}S"),
                                        if rem_secs <= 15 {
                                            ACCENT_ORANGE
                                        } else {
                                            ACCENT_MINT
                                        },
                                    );
                                });
                                ui.add_space(8.0);
                                if brutal_button(ui, "↻ NEW QR / PIN SEKARANG", ACCENT_BLUE)
                                    .clicked()
                                {
                                    trigger_refresh = true;
                                }
                                ui.add_space(6.0);
                                ui.label(
                                    egui::RichText::new(
                                        "Scan QR di iOS / Android / Client — QR & PIN otomatis refresh.",
                                    )
                                    .strong()
                                    .size(11.5)
                                    .color(INK_BLACK),
                                );
                                ui.add_space(4.0);
                                ui.label(
                                    egui::RichText::new(bundle.qr.to_uri())
                                        .monospace()
                                        .size(9.5)
                                        .color(INK_BLACK),
                                );
                            });
                        });
                    }
                    if trigger_refresh {
                        self.request_qr_refresh();
                    }
                    ui.add_space(10.0);
                });
            });
    }
}

fn main() -> eframe::Result<()> {
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_inner_size([460.0, 740.0])
            .with_title("AR // HOST — Neobrutalism Companion"),
        ..Default::default()
    };
    eframe::run_native(
        "AR Remote Desktop — Host",
        options,
        Box::new(|_cc| Ok(Box::<HostApp>::default())),
    )
}
