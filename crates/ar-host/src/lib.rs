//! Host-side logic shared by the CLI daemon and the native Neobrutalism GUI.

pub mod config;
pub mod hotkeys;

pub use ar_capture::{SharedViewport, ViewportState, ZOOM_STEPS};
pub use ar_input::{input_control_permission, request_input_control_permission};

use ar_protocol::error::ProtocolError;
use ar_protocol::input::InputEvent;
use ar_protocol::pairing::{
    new_ephemeral_token, new_pin, now_ms, PairingSession, QrPayload, QR_VERSION,
};
use ar_protocol::telemetry::{EncoderMode, Telemetry};
use ar_protocol::{DeviceInfo, HostOs, SessionConfig};
use ar_transport::mdns::rank_lan_addresses;
use std::sync::Arc;
use thiserror::Error;
use tokio::sync::watch;

#[derive(Debug, Error)]
pub enum HostError {
    #[error("config error: {0}")]
    Config(String),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("protocol error: {0}")]
    Protocol(#[from] ProtocolError),
    #[error("transport error: {0}")]
    Transport(#[from] ar_transport::TransportError),
}

pub use config::HostConfig;

/// Connection transport preference on the host.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum LinkMode {
    /// Prefer USB tethering when plugged in while keeping Wi-Fi/LAN as parallel ICE candidate.
    #[default]
    Auto,
    /// Strictly advertise and bind USB cable interfaces only (zero Wi-Fi traffic).
    UsbOnly,
}

/// Detected direct USB wired network link between laptop and phone (`F-13`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UsbLinkInfo {
    pub kind: &'static str,
    pub iface: String,
    pub ip: String,
    /// `true` for RFC 1918 USB tethering (`172.20.10.x` iPhone / `192.168.42.x` or `usb*`/`rndis*` Android);
    /// `false` for macOS link-local direct Apple USB-NCM (`169.254.x.x`).
    pub is_routable_tether: bool,
}

impl UsbLinkInfo {
    pub fn display_label(&self) -> String {
        format!("{} ({})", self.kind, self.ip)
    }
}

/// Shared runtime controls updated live by the Host GUI, global hotkeys, or
/// remote phone client without restarting the stream.
#[derive(Clone)]
pub struct HostRuntimeControls {
    pub viewport: SharedViewport,
    pub bitrate_kbps: Arc<std::sync::atomic::AtomicU32>,
    pub link_mode: LinkMode,
    /// When `false`, all inbound remote mouse/keyboard events are blocked immediately (`F-34`).
    pub remote_input_enabled: Arc<std::sync::atomic::AtomicBool>,
    /// Reusable permanent access password updated live from Host GUI (`None` = disabled).
    pub permanent_password: Arc<std::sync::Mutex<Option<String>>>,
}

impl HostRuntimeControls {
    pub fn new(initial_bitrate_kbps: u32, link_mode: LinkMode) -> Self {
        Self {
            viewport: SharedViewport::new(),
            bitrate_kbps: Arc::new(std::sync::atomic::AtomicU32::new(
                initial_bitrate_kbps.clamp(500, 30_000),
            )),
            link_mode,
            remote_input_enabled: Arc::new(std::sync::atomic::AtomicBool::new(true)),
            permanent_password: Arc::new(std::sync::Mutex::new(
                HostConfig::load_or_default().normalized_password(),
            )),
        }
    }
}

/// Live operational snapshot observed by `ar-host-ui` or CLI logs.
#[derive(Debug, Clone)]
pub struct HostStatus {
    pub running: bool,
    pub client_connected: bool,
    pub screen_permission: bool,
    pub input_permission: bool,
    pub remote_input_enabled: bool,
    pub remote_input_events: u64,
    pub lan_ip: String,
    pub port: u16,
    pub encoder_mode: EncoderMode,
    pub capture_fps: f32,
    pub encode_fps: f32,
    pub encode_time_ms: f32,
    pub bitrate_kbps: u32,
    pub audio_packets_per_sec: f32,
    pub audio_muted: bool,
    pub zoom: f32,
    pub follow_cursor: bool,
    pub link_mode: LinkMode,
    pub usb_link: Option<String>,
    pub active_pairing: Option<PairingBundle>,
    pub last_event: String,
}

impl Default for HostStatus {
    fn default() -> Self {
        Self {
            running: false,
            client_connected: false,
            screen_permission: screen_capture_permission(),
            input_permission: input_control_permission(),
            remote_input_enabled: true,
            remote_input_events: 0,
            lan_ip: lan_address(),
            port: 7878,
            encoder_mode: EncoderMode::SoftwareFast,
            capture_fps: 0.0,
            encode_fps: 0.0,
            encode_time_ms: 0.0,
            bitrate_kbps: SessionConfig::default().video_bitrate_kbps,
            audio_packets_per_sec: 0.0,
            audio_muted: false,
            zoom: 1.0,
            follow_cursor: true,
            link_mode: LinkMode::Auto,
            usb_link: primary_usb_label(),
            active_pairing: None,
            last_event: "Idle — press START HOST".to_owned(),
        }
    }
}

pub fn screen_capture_permission() -> bool {
    #[cfg(target_os = "macos")]
    {
        ar_capture::macos::screen_capture_permission()
    }
    #[cfg(not(target_os = "macos"))]
    {
        true
    }
}

pub fn request_screen_capture_permission() -> bool {
    #[cfg(target_os = "macos")]
    {
        ar_capture::macos::request_screen_capture_permission()
    }
    #[cfg(not(target_os = "macos"))]
    {
        true
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairingBundle {
    pub session: PairingSession,
    pub qr: QrPayload,
}

impl PairingBundle {
    pub fn new(device: &DeviceInfo, ttl_ms: u64, fingerprint: String) -> Self {
        let session = PairingSession::new(new_ephemeral_token(), new_pin(), ttl_ms);
        let qr = QrPayload {
            version: QR_VERSION,
            ips: device.addresses.clone(),
            port: device.port,
            host_id: device.device_id.clone(),
            token: session.token.clone(),
            fingerprint,
        };
        Self { session, qr }
    }

    /// Terminal card shown by the Fase 1 CLI (real scannable QR + PIN).
    pub fn ascii_card(&self, host_name: &str) -> String {
        let uri = self.qr.to_uri();
        let qr_art = qr_ascii(&uri).unwrap_or_default();
        let width = uri.len().max(host_name.len() + 12).min(96);
        let bar = "=".repeat(width + 4);
        format!(
            "{bar}\n| {host_name:<width$} |\n|\n{qr_art}\n| PAIR LINK (scan with iPhone):\n| {uri}\n|\n| PIN: {pin}   (expires in {ttl}s)\n{bar}",
            bar = bar,
            width = width,
            host_name = host_name,
            qr_art = qr_art,
            uri = uri,
            pin = self.session.pin,
            ttl = self.session.ttl_ms / 1000,
        )
    }

    pub fn is_still_valid(&self) -> bool {
        self.session.is_valid(now_ms())
    }

    pub fn remaining_secs(&self) -> u64 {
        self.session.expires_at_ms().saturating_sub(now_ms()) / 1000
    }
}

/// Query the OS routing table (zero network packets sent) for the primary
/// outbound IPv4 address owning the default route (e.g. Wi-Fi `en0`).
fn default_route_ipv4() -> Option<std::net::Ipv4Addr> {
    let sock = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
    sock.connect("1.1.1.1:80").ok()?;
    match sock.local_addr().ok()?.ip() {
        std::net::IpAddr::V4(v4) if !v4.is_loopback() && !v4.is_link_local() => Some(v4),
        _ => None,
    }
}

/// Returns true for macOS/Linux virtual/tunnel/point-to-point interface names
/// that an iPhone on Wi-Fi LAN cannot reach (e.g. `feth2572`, `utun*`, `awdl*`).
fn is_virtual_interface(name: &str) -> bool {
    const VIRTUAL_PREFIXES: &[&str] = &[
        "lo", "feth", "utun", "awdl", "llw", "anpi", "ap", "bridge", "gif", "stf", "docker",
        "veth", "virbr", "br-", "tun", "tap", "tailscale", "wg",
    ];
    VIRTUAL_PREFIXES.iter().any(|p| name.starts_with(p))
}

/// Classify whether an active IPv4 network interface is a direct phone USB link
/// (iPhone Personal Hotspot USB `172.20.10.x`, Android USB Tethering `usb*`/`rndis*`/`192.168.42.x`,
/// or macOS direct Apple USB-NCM `169.254.x.x`).
pub fn classify_usb_interface(iface_name: &str, ip: std::net::Ipv4Addr) -> Option<UsbLinkInfo> {
    if ip.is_loopback() || ip.is_unspecified() || is_virtual_interface(iface_name) {
        return None;
    }
    let [a, b, c, _] = ip.octets();
    let lower = iface_name.to_ascii_lowercase();
    if a == 172 && b == 20 && c == 10 {
        return Some(UsbLinkInfo {
            kind: "iPhone USB",
            iface: iface_name.to_owned(),
            ip: ip.to_string(),
            is_routable_tether: true,
        });
    }
    if lower.starts_with("usb")
        || lower.starts_with("rndis")
        || lower.starts_with("enx")
        || lower.contains("iphone")
        || (a == 192 && b == 168 && c == 42)
    {
        return Some(UsbLinkInfo {
            kind: "Android/USB",
            iface: iface_name.to_owned(),
            ip: ip.to_string(),
            is_routable_tether: !ip.is_link_local(),
        });
    }
    if ip.is_link_local() && lower.starts_with("en") {
        return Some(UsbLinkInfo {
            kind: "USB-NCM",
            iface: iface_name.to_owned(),
            ip: ip.to_string(),
            is_routable_tether: false,
        });
    }
    None
}

/// Detect all active phone USB network links (routable USB tethering sorted first).
pub fn detect_usb_links() -> Vec<UsbLinkInfo> {
    let mut links: Vec<UsbLinkInfo> = if_addrs::get_if_addrs()
        .ok()
        .map(|ifaces| {
            ifaces
                .into_iter()
                .filter_map(|iface| match iface.ip() {
                    std::net::IpAddr::V4(v4) => classify_usb_interface(&iface.name, v4),
                    _ => None,
                })
                .collect()
        })
        .unwrap_or_default();
    links.sort_by(|a, b| {
        b.is_routable_tether
            .cmp(&a.is_routable_tether)
            .then_with(|| a.ip.cmp(&b.ip))
    });
    links.dedup_by(|a, b| a.ip == b.ip);
    links
}

/// Human-friendly badge text for the best active USB link (if any).
pub fn primary_usb_label() -> Option<String> {
    detect_usb_links().into_iter().next().map(|u| u.display_label())
}

/// All routable LAN/USB IPv4 addresses ranked according to `LinkMode`:
/// - `Auto`: routable USB Tethering (`172.20.10.x` / `192.168.42.x` / `usb*`) FIRST,
///   then OS default-route Wi-Fi/LAN IP, then remaining LAN IPs, then link-local USB-NCM (`169.254.x.x`).
/// - `UsbOnly`: USB links ONLY (falls back to LAN only if no USB interface is active yet).
pub fn lan_addresses_for_mode(mode: LinkMode) -> Vec<String> {
    let usb_links = detect_usb_links();
    let routable_usb: Vec<String> = usb_links
        .iter()
        .filter(|u| u.is_routable_tether)
        .map(|u| u.ip.clone())
        .collect();
    let link_local_usb: Vec<String> = usb_links
        .iter()
        .filter(|u| !u.is_routable_tether)
        .map(|u| u.ip.clone())
        .collect();

    if mode == LinkMode::UsbOnly {
        let mut usb_only = Vec::new();
        for ip in routable_usb.iter().chain(link_local_usb.iter()) {
            if !usb_only.contains(ip) {
                usb_only.push(ip.clone());
            }
        }
        if !usb_only.is_empty() {
            return usb_only;
        }
    }

    let default_ip = default_route_ipv4();
    let physical_ips: Vec<std::net::IpAddr> = if_addrs::get_if_addrs()
        .ok()
        .map(|ifaces| {
            ifaces
                .into_iter()
                .filter(|iface| !iface.is_loopback() && !is_virtual_interface(&iface.name))
                .map(|iface| iface.ip())
                .collect()
        })
        .unwrap_or_default();

    let mut ranked = rank_lan_addresses(physical_ips);
    if let Some(primary) = default_ip {
        let primary_str = primary.to_string();
        ranked.retain(|ip| ip != &primary_str);
        ranked.insert(0, primary_str);
    }

    // Build final priority list: routable USB tether -> Wi-Fi/LAN -> USB-NCM link-local.
    let mut final_ips = Vec::new();
    for ip in routable_usb
        .into_iter()
        .chain(ranked.into_iter())
        .chain(link_local_usb.into_iter())
    {
        if !final_ips.contains(&ip) {
            final_ips.push(ip);
        }
    }
    if final_ips.is_empty() {
        vec!["127.0.0.1".to_owned()]
    } else {
        final_ips
    }
}

/// All routable LAN/USB IPv4 addresses using default `LinkMode::Auto`.
pub fn lan_addresses() -> Vec<String> {
    lan_addresses_for_mode(LinkMode::Auto)
}

/// Primary routable LAN/USB IPv4 address of this machine (usable from iPhone/Android).
pub fn lan_address() -> String {
    lan_addresses()
        .into_iter()
        .next()
        .unwrap_or_else(|| "127.0.0.1".to_owned())
}

pub fn host_os() -> HostOs {
    if cfg!(target_os = "macos") {
        HostOs::MacOS
    } else if cfg!(target_os = "linux") {
        HostOs::Linux
    } else if cfg!(target_os = "windows") {
        HostOs::Windows
    } else {
        HostOs::Unknown
    }
}

pub fn local_device_for_mode(config: &HostConfig, mode: LinkMode) -> DeviceInfo {
    let os = host_os();
    DeviceInfo {
        device_id: config.host_name.clone(),
        name: config.host_name.clone(),
        os,
        os_version: std::env::consts::OS.into(),
        addresses: lan_addresses_for_mode(mode),
        port: config.port,
    }
}

pub fn local_device(config: &HostConfig) -> DeviceInfo {
    local_device_for_mode(config, LinkMode::Auto)
}

pub fn default_pairing_bundle_for_mode(config: &HostConfig, mode: LinkMode) -> PairingBundle {
    PairingBundle::new(
        &local_device_for_mode(config, mode),
        config.pairing_ttl_ms,
        "DTLS-SRTP-LAN".to_owned(),
    )
}

pub fn default_pairing_bundle(config: &HostConfig) -> PairingBundle {
    default_pairing_bundle_for_mode(config, LinkMode::Auto)
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize)]
pub struct HealthReport {
    pub ok: bool,
    pub version: &'static str,
    pub protocol_version: u8,
    pub target_os: &'static str,
    pub default_quality: SessionConfig,
}

pub fn health_report() -> HealthReport {
    HealthReport {
        ok: true,
        version: env!("CARGO_PKG_VERSION"),
        protocol_version: ar_protocol::PROTOCOL_VERSION,
        target_os: std::env::consts::OS,
        default_quality: SessionConfig::default(),
    }
}

/// Render a QR code as terminal ASCII (2x1 modules, no quiet zone).
pub fn qr_ascii(text: &str) -> Result<String, HostError> {
    let code = qrcode::QrCode::new(text)
        .map_err(|e| HostError::Config(format!("QR encode failed: {e}")))?;
    Ok(code
        .render::<char>()
        .quiet_zone(false)
        .module_dimensions(2, 1)
        .build())
}

/// Run the complete host daemon from the CLI (generates a fresh PairingBundle).
pub async fn run(config: HostConfig) -> Result<(), HostError> {
    let bundle = default_pairing_bundle(&config);
    let (_shutdown_tx, shutdown_rx) = watch::channel(false);
    let (status_tx, _status_rx) = watch::channel(HostStatus::default());
    run_with_bundle(config, bundle, shutdown_rx, status_tx).await
}

/// Run the host daemon with a caller-owned `PairingBundle` so the GUI and the
/// signaling server ALWAYS share the exact same QR token & 6-digit PIN, and so
/// the GUI can trigger an instant Kill-Switch shutdown and observe live status.
pub async fn run_with_bundle(
    config: HostConfig,
    bundle: PairingBundle,
    shutdown_rx: watch::Receiver<bool>,
    status_tx: watch::Sender<HostStatus>,
) -> Result<(), HostError> {
    let (_refresh_tx, refresh_rx) = watch::channel(0u64);
    run_with_controls(config, bundle, shutdown_rx, refresh_rx, status_tx).await
}

/// Run the host daemon with automatic QR/PIN rotation on expiry or consumption,
/// plus an optional manual `refresh_rx` trigger from the companion GUI.
pub async fn run_with_controls(
    config: HostConfig,
    bundle: PairingBundle,
    shutdown_rx: watch::Receiver<bool>,
    refresh_rx: watch::Receiver<u64>,
    status_tx: watch::Sender<HostStatus>,
) -> Result<(), HostError> {
    run_with_viewport(
        config,
        bundle,
        SharedViewport::new(),
        shutdown_rx,
        refresh_rx,
        status_tx,
    )
    .await
}

/// Run the host daemon with a caller-shared `SharedViewport` so global laptop
/// hotkeys (`Ctrl +` / `Ctrl -` / `Ctrl 0`), Host GUI buttons, and phone client
/// commands all control host-side Zoom & smooth Follow-Cursor together.
pub async fn run_with_viewport(
    config: HostConfig,
    bundle: PairingBundle,
    viewport: SharedViewport,
    shutdown_rx: watch::Receiver<bool>,
    refresh_rx: watch::Receiver<u64>,
    status_tx: watch::Sender<HostStatus>,
) -> Result<(), HostError> {
    let mut controls = HostRuntimeControls::new(config.quality.video_bitrate_kbps, LinkMode::Auto);
    controls.viewport = viewport;
    run_with_session_controls(config, bundle, controls, shutdown_rx, refresh_rx, status_tx).await
}

/// Run the host daemon with full live runtime controls: shared Viewport Zoom,
/// live Bitrate adjustment (up to 25+ Mbps), and USB Wired / Auto link mode.
pub async fn run_with_session_controls(
    config: HostConfig,
    bundle: PairingBundle,
    controls: HostRuntimeControls,
    shutdown_rx: watch::Receiver<bool>,
    mut refresh_rx: watch::Receiver<u64>,
    status_tx: watch::Sender<HostStatus>,
) -> Result<(), HostError> {
    use ar_protocol::signaling::{ControlCommand, SignalingMessage};
    use ar_transport::webrtc_transport::WebRtcPeer;
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
    use std::time::{Duration, Instant};

    config.validate()?;
    println!("{}", bundle.ascii_card(&config.host_name));

    let viewport = controls.viewport.clone();
    let live_bitrate = controls.bitrate_kbps.clone();
    let link_mode = controls.link_mode;
    let remote_input_enabled = controls.remote_input_enabled.clone();
    let live_password = controls.permanent_password.clone();
    let initial_password = live_password
        .lock()
        .ok()
        .and_then(|g| g.clone())
        .or_else(|| config.normalized_password());
    let input_dispatcher = Arc::new(RemoteInputDispatcher::new(
        viewport.clone(),
        remote_input_enabled.clone(),
    ));

    let device = local_device_for_mode(&config, link_mode);
    let primary_ip = device
        .addresses
        .first()
        .cloned()
        .unwrap_or_else(|| "127.0.0.1".to_owned());
    let initial_usb = primary_usb_label();

    let mdns = ar_transport::mdns::MdnsDiscovery::new()?;
    mdns.advertise(&device)?;
    println!(
        "[ar-host] mDNS: {} ({primary_ip}:{}, mode={link_mode:?}, usb={:?})",
        ar_transport::mdns::SERVICE_TYPE,
        config.port,
        initial_usb
    );

    let (state, mut host_rx) = ar_transport::signaling::SignalingState::new_with_password(
        bundle.session.clone(),
        initial_password.clone(),
    );
    let addr = format!("{}:{}", config.bind_addr, config.port);
    println!(
        "[ar-host] signaling: http://{addr}/health | /pair | /pair/qr | ws://{addr}/signal (permanent_password={})",
        if initial_password.is_some() { "ENABLED" } else { "OFF" }
    );

    let initial_vp = viewport.snapshot();
    let start_event = if link_mode == LinkMode::UsbOnly && initial_usb.is_none() {
        format!("USB belum terdeteksi — aktifkan Hotspot USB / Tethering (fallback {primary_ip}:{})", config.port)
    } else if let Some(usb) = &initial_usb {
        format!("Ready on {primary_ip}:{} • ⚡ {usb}", config.port)
    } else {
        format!("Listening on {primary_ip}:{} — waiting for client", config.port)
    };
    let _ = status_tx.send(HostStatus {
        running: true,
        client_connected: false,
        screen_permission: screen_capture_permission(),
        input_permission: input_control_permission(),
        remote_input_enabled: remote_input_enabled.load(Ordering::Acquire),
        remote_input_events: 0,
        lan_ip: primary_ip.clone(),
        port: config.port,
        encoder_mode: EncoderMode::SoftwareFast,
        bitrate_kbps: live_bitrate.load(Ordering::Acquire),
        zoom: initial_vp.zoom,
        follow_cursor: initial_vp.follow_cursor,
        link_mode,
        usb_link: initial_usb.clone(),
        active_pairing: Some(bundle.clone()),
        last_event: start_event,
        ..HostStatus::default()
    });

    // Global laptop keyboard shortcuts (`Ctrl +` / `Ctrl -` / `Ctrl 0` / `Ctrl+Alt/Opt+F`).
    let hotkey_task = hotkeys::spawn_hotkey_listener(viewport.clone(), shutdown_rx.clone());

    // Auto-refresh QR & 6-digit PIN whenever expired, already consumed, manually
    // requested by GUI, OR when a USB cable / tethering interface is hot-plugged;
    // also broadcasts live Accessibility & Remote Input status changes (`F-34`).
    let rot_state = state.clone();
    let rot_config = config.clone();
    let rot_status = status_tx.clone();
    let mut rot_shutdown = shutdown_rx.clone();
    let rot_remote_enabled = remote_input_enabled.clone();
    let rot_dispatcher = input_dispatcher.clone();
    let rot_live_pw = live_password.clone();
    let pairing_rotator = tokio::spawn(async move {
        let mut tick = tokio::time::interval(Duration::from_secs(1));
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let mut refresh_closed = false;
        let mut last_usb = initial_usb;
        let mut last_input_enabled = rot_remote_enabled.load(Ordering::Acquire);
        let mut last_input_perm = input_control_permission();
        let mut last_pw = initial_password;
        loop {
            let manual_trigger = tokio::select! {
                _ = rot_shutdown.changed() => {
                    if *rot_shutdown.borrow() {
                        break;
                    }
                    continue;
                }
                res = refresh_rx.changed(), if !refresh_closed => {
                    if res.is_err() {
                        refresh_closed = true;
                        false
                    } else {
                        true
                    }
                }
                _ = tick.tick() => false,
            };

            let cur_pw = rot_live_pw.lock().ok().and_then(|g| g.clone());
            if cur_pw != last_pw {
                last_pw = cur_pw.clone();
                rot_state.set_permanent_password(cur_pw).await;
            }

            let cur_input_enabled = rot_remote_enabled.load(Ordering::Acquire);
            let cur_input_perm = input_control_permission();
            let cur_events = rot_dispatcher.event_count();
            if cur_input_enabled != last_input_enabled || cur_input_perm != last_input_perm {
                if !cur_input_enabled && last_input_enabled {
                    rot_dispatcher.release_all();
                }
                last_input_enabled = cur_input_enabled;
                last_input_perm = cur_input_perm;
                rot_status.send_modify(|s| {
                    s.input_permission = cur_input_perm;
                    s.remote_input_enabled = cur_input_enabled;
                    s.remote_input_events = cur_events;
                });
                rot_state
                    .broadcast(SignalingMessage::InputStatus {
                        enabled: cur_input_enabled,
                        accessibility_granted: cur_input_perm,
                        host_os: host_os(),
                    })
                    .await;
            } else {
                rot_status.send_modify(|s| {
                    s.remote_input_events = cur_events;
                });
            }

            let current_usb = primary_usb_label();
            let usb_changed = current_usb != last_usb;
            if usb_changed {
                last_usb = current_usb.clone();
                rot_status.send_modify(|s| s.usb_link = current_usb.clone());
            }

            let needs_rotate = {
                let session = rot_state.pairing.lock().await;
                manual_trigger || usb_changed || session.used || now_ms() >= session.expires_at_ms()
            };
            if !needs_rotate {
                continue;
            }
            let next_bundle = default_pairing_bundle_for_mode(&rot_config, link_mode);
            let next_ip = next_bundle
                .qr
                .ips
                .first()
                .cloned()
                .unwrap_or_else(|| "127.0.0.1".to_owned());
            let next_pin = next_bundle.session.pin.clone();
            {
                let mut session = rot_state.pairing.lock().await;
                *session = next_bundle.session.clone();
            }
            println!("[ar-host] refreshed QR/PIN -> {next_pin} ({next_ip})");
            rot_status.send_modify(|s| {
                s.lan_ip = next_ip.clone();
                s.usb_link = current_usb.clone();
                s.active_pairing = Some(next_bundle);
                if !s.client_connected {
                    s.last_event = if usb_changed {
                        match &current_usb {
                            Some(u) => format!("⚡ Kabel USB terdeteksi: {u} (QR diperbarui)"),
                            None => format!("Kabel USB terputus — pakai {next_ip}"),
                        }
                    } else {
                        format!("QR & PIN diperbarui (PIN: {next_pin})")
                    };
                }
            });
        }
    });

    let peer_slot: Arc<std::sync::RwLock<Option<Arc<WebRtcPeer>>>> =
        Arc::new(std::sync::RwLock::new(None));
    let force_keyframe = Arc::new(AtomicBool::new(true));
    let audio_muted = Arc::new(AtomicBool::new(false));
    let audio_packets_sent = Arc::new(AtomicU64::new(0));

    // Host = Offerer per docs/ARCHITECTURE.md.
    // On `Hello` from an authenticated client, host creates peer with H.264 +
    // Opus + 3 DataChannels, gathers LAN ICE candidates, and sends SDP Offer.
    let rtc_state = state.clone();
    let rtc_peer = peer_slot.clone();
    let rtc_keyframe = force_keyframe.clone();
    let rtc_muted = audio_muted.clone();
    let rtc_quality = config.quality.clone();
    let rtc_status = status_tx.clone();
    let rtc_viewport = viewport.clone();
    let rtc_bitrate = live_bitrate.clone();
    let rtc_dispatcher = input_dispatcher.clone();
    let rtc_remote_enabled = remote_input_enabled.clone();
    let rtc_task = tokio::spawn(async move {
        let mut input_dc_task: Option<tokio::task::JoinHandle<()>> = None;
        while let Some(message) = host_rx.recv().await {
            match message {
                SignalingMessage::Hello { device: client_dev } => {
                    println!("[webrtc] client hello from '{}' — creating Offer", client_dev.name);
                    if let Some(old_task) = input_dc_task.take() {
                        old_task.abort();
                    }
                    rtc_dispatcher.release_all();
                    let previous = rtc_peer.write().ok().and_then(|mut g| g.take());
                    if let Some(old) = previous {
                        old.close().await;
                    }
                    // Refresh live USB + LAN addresses right on connect so hot-plugged
                    // USB cables immediately supply direct ICE host candidates!
                    let live_udp_addrs: Vec<String> = lan_addresses_for_mode(link_mode)
                        .into_iter()
                        .map(|ip| format!("{ip}:0"))
                        .collect();
                    match WebRtcPeer::new_with_udp_addrs(live_udp_addrs).await {
                        Ok(mut candidate) => {
                            if let Err(error) = candidate.create_channels().await {
                                eprintln!("[webrtc] data channels: {error}");
                                continue;
                            }
                            if let Err(error) = candidate.add_video_track().await {
                                eprintln!("[webrtc] video track: {error}");
                                continue;
                            }
                            if let Err(error) = candidate.add_audio_track().await {
                                eprintln!("[webrtc] audio track: {error}");
                                continue;
                            }
                            match candidate.create_offer().await {
                                Ok(offer_sdp) => {
                                    let peer = Arc::new(candidate);
                                    // Pump ultra-low-latency remote input arriving on `input-fast`
                                    // and `ctrl-reliable` DataChannels directly into `ar-input`.
                                    if let Some(mut dc_rx) = peer.take_incoming().await {
                                        let disp = rtc_dispatcher.clone();
                                        let st = rtc_status.clone();
                                        input_dc_task = Some(tokio::spawn(async move {
                                            while let Some((_label, bytes)) = dc_rx.recv().await {
                                                if let Some(ev) = decode_input_payload(&bytes) {
                                                    if let Err(msg) = disp.dispatch(ev) {
                                                        st.send_modify(|s| {
                                                            s.input_permission = input_control_permission();
                                                            s.last_event = msg;
                                                        });
                                                    }
                                                }
                                            }
                                        }));
                                    }
                                    if let Ok(mut g) = rtc_peer.write() {
                                        *g = Some(peer);
                                    }
                                    rtc_state
                                        .broadcast(SignalingMessage::Offer {
                                            sdp: offer_sdp,
                                            config: Some(rtc_quality.clone()),
                                        })
                                        .await;
                                    rtc_status.send_modify(|s| {
                                        s.last_event = format!(
                                            "Offer sent to '{}' (H.264 + Opus)",
                                            client_dev.name
                                        );
                                    });
                                    println!("[webrtc] offer sent (H.264 + Opus + DataChannels)");
                                }
                                Err(error) => eprintln!("[webrtc] create_offer failed: {error}"),
                            }
                        }
                        Err(error) => eprintln!("[webrtc] peer init failed: {error}"),
                    }
                }
                SignalingMessage::Answer { sdp } => {
                    let maybe_peer = rtc_peer.read().ok().and_then(|g| g.clone());
                    if let Some(peer) = maybe_peer {
                        match peer.accept_answer(sdp).await {
                            Ok(()) => {
                                println!("[webrtc] answer accepted — waiting for DTLS/ICE connect");
                                rtc_keyframe.store(true, Ordering::Release);
                                let kf = rtc_keyframe.clone();
                                let peer_wait = peer.clone();
                                let st = rtc_status.clone();
                                let vp_sync = rtc_viewport.clone();
                                let sig_sync = rtc_state.clone();
                                let inp_en = rtc_remote_enabled.clone();
                                tokio::spawn(async move {
                                    if peer_wait.wait_connected(Duration::from_secs(10)).await {
                                        println!("[webrtc] peer CONNECTED — requesting immediate IDR keyframes");
                                        kf.store(true, Ordering::Release);
                                        let snap = vp_sync.snapshot();
                                        let acc_ok = input_control_permission();
                                        let en = inp_en.load(Ordering::Acquire);
                                        sig_sync
                                            .broadcast(SignalingMessage::ViewportStatus {
                                                zoom: snap.zoom,
                                                follow_cursor: snap.follow_cursor,
                                            })
                                            .await;
                                        sig_sync
                                            .broadcast(SignalingMessage::InputStatus {
                                                enabled: en,
                                                accessibility_granted: acc_ok,
                                                host_os: host_os(),
                                            })
                                            .await;
                                        st.send_modify(|s| {
                                            s.client_connected = true;
                                            s.input_permission = acc_ok;
                                            s.remote_input_enabled = en;
                                            s.zoom = snap.zoom;
                                            s.follow_cursor = snap.follow_cursor;
                                            s.last_event = "Client connected — streaming H.264 + Opus".to_owned();
                                        });
                                        // Pulse a second IDR shortly after DTLS settles so iOS VideoToolbox locks immediately.
                                        tokio::time::sleep(Duration::from_millis(500)).await;
                                        kf.store(true, Ordering::Release);
                                    }
                                });
                            }
                            Err(error) => eprintln!("[webrtc] accept_answer failed: {error}"),
                        }
                    }
                }
                SignalingMessage::IceCandidate {
                    candidate,
                    sdp_mid,
                    sdp_mline_index,
                } => {
                    let maybe_peer = rtc_peer.read().ok().and_then(|g| g.clone());
                    if let Some(peer) = maybe_peer {
                        if let Err(error) =
                            peer.add_ice_candidate(candidate, sdp_mid, sdp_mline_index).await
                        {
                            tracing::warn!("[webrtc] add_ice_candidate: {error}");
                        }
                    }
                }
                SignalingMessage::Control { command } => match command {
                    ControlCommand::RequestKeyframe => {
                        rtc_keyframe.store(true, Ordering::Release);
                    }
                    ControlCommand::MuteAudio(muted) => {
                        rtc_muted.store(muted, Ordering::Release);
                        rtc_status.send_modify(|s| s.audio_muted = muted);
                    }
                    ControlCommand::SetBitrate(kbps) => {
                        let clamped = kbps.clamp(500, 30_000);
                        rtc_bitrate.store(clamped, Ordering::Release);
                        rtc_keyframe.store(true, Ordering::Release);
                        println!("[bitrate] remote client -> {clamped} kbps");
                    }
                    ControlCommand::SetViewport {
                        zoom,
                        follow_cursor,
                    } => {
                        let prev = rtc_viewport.snapshot();
                        let next = rtc_viewport.set(zoom, follow_cursor);
                        // Avoid forcing heavy IDR keyframes on every tiny continuous
                        // pinch-zoom increment; still force IDR on large steps or 1.0x reset.
                        if (next.zoom - prev.zoom).abs() >= 0.35 || next.zoom <= 1.01 {
                            rtc_keyframe.store(true, Ordering::Release);
                        }
                        println!(
                            "[viewport] remote client -> zoom {:.2}x (follow_cursor={})",
                            next.zoom, next.follow_cursor
                        );
                    }
                    ControlCommand::Disconnect | ControlCommand::KillSwitch => {
                        if let Some(old_task) = input_dc_task.take() {
                            old_task.abort();
                        }
                        rtc_dispatcher.release_all();
                        let previous = rtc_peer.write().ok().and_then(|mut g| g.take());
                        if let Some(old) = previous {
                            old.close().await;
                        }
                        rtc_status.send_modify(|s| {
                            s.client_connected = false;
                            s.last_event = "Client disconnected".to_owned();
                        });
                    }
                    _ => {}
                },
                SignalingMessage::Input { event } => {
                    if let Err(msg) = rtc_dispatcher.dispatch(event) {
                        rtc_status.send_modify(|s| {
                            s.input_permission = input_control_permission();
                            s.last_event = msg;
                        });
                    }
                }
                SignalingMessage::Ping { nonce } => {
                    rtc_state
                        .broadcast(SignalingMessage::Pong { nonce })
                        .await;
                }
                _ => {}
            }
        }
    });

    #[cfg(any(target_os = "macos", target_os = "linux", target_os = "windows"))]
    let (media_task, audio_task) = {
        use ar_capture::{AudioReceiver, CaptureTarget, VideoCapturer};
        use ar_codec::software::SoftwareEncoderConfig;
        use ar_codec::{OpusAudioEncoder, SoftwareH264Encoder, VideoEncoder};

        let quality = config.quality.clone();
        let media_state = state.clone();
        let media_peer = peer_slot.clone();
        let media_kf = force_keyframe.clone();
        let media_shutdown = shutdown_rx.clone();
        let media_status = status_tx.clone();
        let media_audio_pkts = audio_packets_sent.clone();
        let media_viewport = viewport.clone();
        let media_bitrate = live_bitrate.clone();

        let (audio_handle_tx, audio_handle_rx) =
            std::sync::mpsc::sync_channel::<Box<dyn AudioReceiver>>(1);

        // Dedicated system-audio -> Opus -> WebRTC audio track thread.
        let aud_peer = peer_slot.clone();
        let aud_muted = audio_muted.clone();
        let aud_shutdown = shutdown_rx.clone();
        let aud_bitrate = quality.audio_bitrate_kbps;
        let aud_counter = audio_packets_sent.clone();
        let audio_task = tokio::task::spawn_blocking(move || {
            let Ok(audio_rx) = audio_handle_rx.recv() else {
                return;
            };
            let mut opus = match OpusAudioEncoder::new(aud_bitrate) {
                Ok(enc) => enc,
                Err(error) => {
                    eprintln!("[audio] Opus init failed: {error}");
                    return;
                }
            };
            let rt = match tokio::runtime::Handle::try_current() {
                Ok(h) => h,
                Err(_) => return,
            };
            let mut was_audio_connected = false;
            let mut next_send_at: Option<Instant> = None;
            while !*aud_shutdown.borrow() {
                let Some(chunk) = audio_rx.next_chunk(Duration::from_millis(100)) else {
                    continue;
                };
                if aud_muted.load(Ordering::Acquire) {
                    opus.clear_buffer();
                    next_send_at = None;
                    continue;
                }
                let peer = aud_peer.read().ok().and_then(|g| g.clone());
                let Some(peer) = peer else {
                    if was_audio_connected {
                        was_audio_connected = false;
                        opus.clear_buffer();
                        next_send_at = None;
                    }
                    continue;
                };
                if !peer.is_connected() {
                    if was_audio_connected {
                        was_audio_connected = false;
                        opus.clear_buffer();
                        next_send_at = None;
                    }
                    continue;
                }
                if !was_audio_connected {
                    was_audio_connected = true;
                    opus.clear_buffer();
                    next_send_at = None;
                }
                match opus.push_and_encode(&chunk) {
                    Ok(packets) => {
                        for pkt in packets {
                            let step = Duration::from_millis(u64::from(pkt.frame_ms));
                            let now = Instant::now();
                            // Smooth metronome pacing: keeps RTP audio packet arrivals steady at
                            // 20 ms intervals so iOS WebRTC NetEQ never expands its jitter buffer.
                            let target = match next_send_at {
                                Some(t) if now < t => {
                                    let wait = (t - now).min(Duration::from_millis(18));
                                    std::thread::sleep(wait);
                                    t
                                }
                                Some(t) if now.saturating_duration_since(t) <= Duration::from_millis(60) => t,
                                _ => now,
                            };
                            next_send_at = Some(target + step);

                            if let Err(err) = rt.block_on(peer.write_audio(pkt.data, step)) {
                                tracing::warn!("[audio] write_audio error: {err}");
                            } else {
                                aud_counter.fetch_add(1, Ordering::Relaxed);
                            }
                        }
                    }
                    Err(err) => tracing::warn!("[audio] opus encode error: {err}"),
                }
            }
        });

        let media_task = tokio::task::spawn_blocking(move || {
            #[cfg(target_os = "macos")]
            let mut capturer = ar_capture::ScreenCaptureKitCapturer::new(
                quality.width,
                quality.height,
                u32::from(quality.fps),
            );
            #[cfg(any(target_os = "linux", target_os = "windows"))]
            let mut capturer = ar_capture::DesktopCapturer::new_with_viewport(
                quality.width,
                quality.height,
                u32::from(quality.fps),
                media_viewport.clone(),
            );
            let _ = audio_handle_tx.send(Box::new(capturer.audio_receiver()));
            if let Err(error) = VideoCapturer::start(&mut capturer, CaptureTarget::FullDisplay(0)) {
                eprintln!("[media] capture start failed: {error}");
                media_status.send_modify(|s| {
                    s.screen_permission = screen_capture_permission();
                    s.last_event = format!("Screen capture failed: {error}");
                });
                return;
            }

            let cores = std::thread::available_parallelism().map_or(4, |n| n.get());
            let budget = SoftwareEncoderConfig::from_cpu_budget(cores);

            // Auto-select fastest verified encoder:
            // - macOS: VideoToolbox HW probe -> VideoToolbox SW -> OpenH264 SW-FAST
            // - Linux / Windows: OpenH264 Complexity::Low (9.8 ms/frame @ 720p)
            let mut encoder: Box<dyn VideoEncoder> = {
                #[allow(unused_mut)]
                let mut selected: Option<Box<dyn VideoEncoder>> = None;
                #[cfg(target_os = "macos")]
                if quality.prefer_hw_encoder {
                    for require_hw in [true, false] {
                        match ar_codec::VideoToolboxEncoder::new_verified(
                            quality.width,
                            quality.height,
                            quality.fps,
                            quality.video_bitrate_kbps,
                            require_hw,
                            Duration::from_millis(25),
                        ) {
                            Ok((vt, frame_ms)) => {
                                println!(
                                    "[media] selected VideoToolbox (require_hw={require_hw}) — verified frame={:.1}ms",
                                    frame_ms.as_secs_f32() * 1000.0
                                );
                                selected = Some(Box::new(vt));
                                break;
                            }
                            Err(err) => {
                                println!("[media] VideoToolbox(hw={require_hw}) skipped: {err}");
                            }
                        }
                    }
                }
                match selected {
                    Some(enc) => enc,
                    None => match SoftwareH264Encoder::new(
                        quality.width,
                        quality.height,
                        quality.fps,
                        quality.video_bitrate_kbps,
                        budget,
                    ) {
                        Ok(sw) => {
                            println!(
                                "[media] selected OpenH264 SW-FAST ({} threads, Complexity::Low)",
                                budget.max_threads
                            );
                            Box::new(sw)
                        }
                        Err(error) => {
                            eprintln!("[media] encoder init failed: {error}");
                            media_status.send_modify(|s| {
                                s.last_event = format!("Encoder init failed: {error}");
                            });
                            VideoCapturer::stop(&mut capturer);
                            return;
                        }
                    },
                }
            };
            let active_mode = encoder.mode();
            media_status.send_modify(|s| {
                s.encoder_mode = active_mode;
            });
            println!(
                "[media] capture ready: {}x{}@{} {}kbps {} (idle until iPhone connects)",
                quality.width,
                quality.height,
                quality.fps,
                quality.video_bitrate_kbps,
                active_mode.badge()
            );

            let rt = match tokio::runtime::Handle::try_current() {
                Ok(h) => h,
                Err(_) => {
                    VideoCapturer::stop(&mut capturer);
                    return;
                }
            };

            let nominal_frame =
                Duration::from_micros(1_000_000 / u64::from(quality.fps.max(1)));
            let mut captured = 0u64;
            let mut encoded = 0u64;
            let mut total_encode_ms = 0f32;
            let mut window = Instant::now();
            let mut last_video_sent = Instant::now();
            let mut was_connected = false;
            let mut last_write_err_log = Instant::now() - Duration::from_secs(10);

            let mut last_vp = media_viewport.snapshot();
            let mut active_bitrate_kbps = quality.video_bitrate_kbps;
            while !*media_shutdown.borrow() {
                capturer.sync_viewport(&media_viewport);
                let desired_bitrate = media_bitrate.load(Ordering::Acquire).clamp(500, 30_000);
                if desired_bitrate != active_bitrate_kbps {
                    active_bitrate_kbps = desired_bitrate;
                    encoder.set_bitrate(desired_bitrate);
                    encoder.request_keyframe();
                    println!("[media] live bitrate -> {:.1} Mbps", desired_bitrate as f32 / 1000.0);
                    media_status.send_modify(|s| {
                        s.bitrate_kbps = desired_bitrate;
                        s.last_event = format!(
                            "Bitrate live -> {:.1} Mbps",
                            desired_bitrate as f32 / 1000.0
                        );
                    });
                }
                let cur_vp = media_viewport.snapshot();
                let zoom_delta = (cur_vp.zoom - last_vp.zoom).abs();
                let zoom_changed = zoom_delta > 0.005;
                if zoom_changed || cur_vp.follow_cursor != last_vp.follow_cursor {
                    last_vp = cur_vp;
                    if zoom_delta >= 0.35 || (zoom_changed && cur_vp.zoom <= 1.01) {
                        media_kf.store(true, Ordering::Release);
                    }
                    media_status.send_modify(|s| {
                        s.zoom = cur_vp.zoom;
                        s.follow_cursor = cur_vp.follow_cursor;
                        s.last_event = format!(
                            "Zoom {:.2}× • Follow Cursor: {}",
                            cur_vp.zoom,
                            if cur_vp.follow_cursor { "ON" } else { "OFF" }
                        );
                    });
                    let st_broadcast = media_state.clone();
                    rt.spawn(async move {
                        st_broadcast
                            .broadcast(SignalingMessage::ViewportStatus {
                                zoom: cur_vp.zoom,
                                follow_cursor: cur_vp.follow_cursor,
                            })
                            .await;
                    });
                }

                let Some(frame) = capturer.next_frame(Duration::from_millis(16)) else {
                    continue;
                };

                let peer = media_peer.read().ok().and_then(|g| g.clone());
                let is_connected = peer.as_ref().is_some_and(|p| p.is_connected());

                if !is_connected {
                    if was_connected {
                        was_connected = false;
                        media_status.send_modify(|s| {
                            s.client_connected = false;
                            s.capture_fps = 0.0;
                            s.encode_fps = 0.0;
                            s.last_event = "iPhone disconnected — host idle".to_owned();
                        });
                    }
                    continue;
                }

                if !was_connected {
                    was_connected = true;
                    last_video_sent = Instant::now();
                    encoder.request_keyframe();
                }
                if media_kf.swap(false, Ordering::AcqRel) {
                    encoder.request_keyframe();
                }

                let started = Instant::now();
                match encoder.encode(frame) {
                    Ok(Some(packet)) => {
                        encoded += 1;
                        // Use REAL wall-clock elapsed duration so RTP 90 kHz timestamps
                        // track wall clock 1:1 and never balloon iOS WebRTC's jitter buffer!
                        let now = Instant::now();
                        let actual_dur = now
                            .saturating_duration_since(last_video_sent)
                            .clamp(Duration::from_millis(2), Duration::from_millis(500));
                        last_video_sent = now;
                        let send_dur = if encoded == 1 { nominal_frame } else { actual_dur };

                        if let Some(peer) = peer.as_ref() {
                            if let Err(err) =
                                rt.block_on(peer.write_video(packet.data, send_dur))
                            {
                                if last_write_err_log.elapsed() >= Duration::from_secs(2) {
                                    eprintln!("[media] write_video error: {err}");
                                    last_write_err_log = Instant::now();
                                }
                            }
                        }
                    }
                    Ok(None) => {}
                    Err(err) => {
                        if last_write_err_log.elapsed() >= Duration::from_secs(2) {
                            eprintln!("[media] encode error: {err}");
                            last_write_err_log = Instant::now();
                        }
                    }
                }
                total_encode_ms += started.elapsed().as_secs_f32() * 1000.0;
                captured += 1;

                if window.elapsed() >= Duration::from_millis(500) {
                    let seconds = window.elapsed().as_secs_f32().max(0.001);
                    let cap_fps = captured as f32 / seconds;
                    let enc_fps = encoded as f32 / seconds;
                    let avg_enc_ms = total_encode_ms / captured.max(1) as f32;
                    let audio_pps =
                        media_audio_pkts.swap(0, Ordering::Relaxed) as f32 / seconds;
                    let est_cpu = ((avg_enc_ms * enc_fps) / (10.0 * cores as f32)).clamp(0.0, 100.0);

                    let telemetry = Telemetry {
                        timestamp_ms: now_ms(),
                        capture_fps: cap_fps,
                        encode_fps: enc_fps,
                        encode_time_ms: avg_enc_ms,
                        bitrate_kbps: active_bitrate_kbps,
                        cpu_percent: est_cpu,
                        rtt_ms: 0,
                        dropped_frames: 0,
                        encoder_mode: active_mode,
                    };
                    println!(
                        "[media] {} video={cap_fps:.1}/{enc_fps:.1}fps enc={avg_enc_ms:.1}ms audio={audio_pps:.0}pkt/s",
                        active_mode.badge()
                    );
                    media_status.send_modify(|s| {
                        s.client_connected = true;
                        s.encoder_mode = active_mode;
                        s.capture_fps = cap_fps;
                        s.encode_fps = enc_fps;
                        s.encode_time_ms = avg_enc_ms;
                        s.bitrate_kbps = active_bitrate_kbps;
                        s.audio_packets_per_sec = audio_pps;
                    });
                    let st_broadcast = media_state.clone();
                    rt.spawn(async move {
                        st_broadcast
                            .broadcast(SignalingMessage::Telemetry(telemetry))
                            .await;
                    });
                    captured = 0;
                    encoded = 0;
                    total_encode_ms = 0.0;
                    window = Instant::now();
                }
            }

            VideoCapturer::stop(&mut capturer);
        });

        (media_task, audio_task)
    };

    let result =
        ar_transport::signaling::serve_with_shutdown(state.clone(), &addr, shutdown_rx.clone())
            .await;

    // Clean teardown on Kill-Switch / shutdown.
    input_dispatcher.release_all();
    state.revoke_all().await;
    let remaining = peer_slot.write().ok().and_then(|mut g| g.take());
    if let Some(peer) = remaining {
        peer.close().await;
    }
    rtc_task.abort();
    pairing_rotator.abort();
    hotkey_task.abort();
    #[cfg(any(target_os = "macos", target_os = "linux", target_os = "windows"))]
    {
        media_task.abort();
        audio_task.abort();
    }
    mdns.shutdown();
    status_tx.send_modify(|s| {
        s.running = false;
        s.client_connected = false;
        s.last_event = "Stopped".to_owned();
    });

    result.map_err(HostError::from)
}

/// Thread-safe zoom-aware remote input injector shared by WebRTC DataChannels
/// (`input-fast` / `ctrl-reliable`) and the WebSocket signaling fallback.
struct RemoteInputDispatcher {
    injector: std::sync::Mutex<Box<dyn ar_input::InputInjector>>,
    viewport: SharedViewport,
    enabled: Arc<std::sync::atomic::AtomicBool>,
    events_count: std::sync::atomic::AtomicU64,
    last_err_log: std::sync::Mutex<Option<std::time::Instant>>,
}

impl RemoteInputDispatcher {
    fn new(
        viewport: SharedViewport,
        enabled: Arc<std::sync::atomic::AtomicBool>,
    ) -> Self {
        Self {
            injector: std::sync::Mutex::new(ar_input::create_platform_injector()),
            viewport,
            enabled,
            events_count: std::sync::atomic::AtomicU64::new(0),
            last_err_log: std::sync::Mutex::new(None),
        }
    }

    fn event_count(&self) -> u64 {
        self.events_count.load(std::sync::atomic::Ordering::Relaxed)
    }

    fn release_all(&self) {
        if let Ok(mut inj) = self.injector.lock() {
            inj.release_all();
        }
    }

    fn dispatch(&self, event: InputEvent) -> Result<(), String> {
        if !self.enabled.load(std::sync::atomic::Ordering::Acquire) {
            return Ok(());
        }
        // Transform coordinates cleanly through the live Host Viewport Zoom so
        // Direct-Touch taps on a zoomed screen land on the exact pixel tapped!
        let mapped = match event {
            InputEvent::MouseMoveAbs { x, y } => {
                let (dx, dy) = self.viewport.map_viewport_to_display(x, y);
                InputEvent::MouseMoveAbs { x: dx, y: dy }
            }
            InputEvent::MouseMoveRel { dx, dy } => {
                let (sdx, sdy) = self.viewport.scale_relative_delta(dx, dy);
                InputEvent::MouseMoveRel { dx: sdx, dy: sdy }
            }
            other => other,
        };
        let res = match self.injector.lock() {
            Ok(mut inj) => inj.inject(mapped),
            Err(_) => return Ok(()),
        };
        match res {
            Ok(()) => {
                self.events_count
                    .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                Ok(())
            }
            Err(err) => {
                let should_report = self
                    .last_err_log
                    .lock()
                    .map(|mut slot| {
                        let now = std::time::Instant::now();
                        let emit = slot
                            .map(|prev| now.duration_since(prev) >= std::time::Duration::from_secs(3))
                            .unwrap_or(true);
                        if emit {
                            *slot = Some(now);
                        }
                        emit
                    })
                    .unwrap_or(false);
                if should_report {
                    eprintln!("[input] {err}");
                    Err(format!("Remote input: {err}"))
                } else {
                    Ok(())
                }
            }
        }
    }
}

/// Decode a remote input payload from WebRTC DataChannel (`input-fast` / `ctrl-reliable`).
/// Accepts raw `InputEvent` JSON, wrapped `SignalingMessage::Input` JSON, or compact `bincode`.
pub fn decode_input_payload(bytes: &[u8]) -> Option<InputEvent> {
    if bytes.is_empty() {
        return None;
    }
    if bytes[0] == b'{' {
        if let Ok(ev) = serde_json::from_slice::<InputEvent>(bytes) {
            return Some(ev);
        }
        if let Ok(ar_protocol::signaling::SignalingMessage::Input { event }) =
            serde_json::from_slice::<ar_protocol::signaling::SignalingMessage>(bytes)
        {
            return Some(event);
        }
    }
    ar_protocol::decode::<InputEvent>(bytes).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use ar_protocol::pairing::DEFAULT_PAIRING_TTL_MS;

    #[test]
    fn default_ttl_is_five_minutes() {
        assert_eq!(DEFAULT_PAIRING_TTL_MS, 300_000);
    }

    #[test]
    fn pairing_card_contains_pin_and_uri() {
        let config = HostConfig::default();
        let bundle = default_pairing_bundle(&config);
        let card = bundle.ascii_card(&config.host_name);
        assert!(card.contains(&bundle.session.pin));
        assert!(card.contains("arremote://pair?v=1"));
        assert!(!qr_ascii(&bundle.qr.to_uri()).unwrap().is_empty());
        assert!(bundle.is_still_valid());
        assert!(bundle.remaining_secs() > 0);
    }

    #[test]
    fn health_report_is_ok() {
        let report = health_report();
        assert!(report.ok);
        assert_eq!(report.protocol_version, 1);
    }

    #[test]
    fn virtual_interfaces_are_excluded_from_lan_selection() {
        assert!(is_virtual_interface("feth2572"));
        assert!(is_virtual_interface("utun4"));
        assert!(is_virtual_interface("awdl0"));
        assert!(is_virtual_interface("bridge100"));
        assert!(is_virtual_interface("docker0"));
        assert!(!is_virtual_interface("en0"));
        assert!(!is_virtual_interface("wlan0"));
    }

    #[test]
    fn usb_interface_classifier_recognizes_iphone_android_and_ncm() {
        use std::net::Ipv4Addr;

        let iphone = classify_usb_interface("en5", Ipv4Addr::new(172, 20, 10, 2))
            .expect("iPhone USB tethering");
        assert_eq!(iphone.kind, "iPhone USB");
        assert!(iphone.is_routable_tether);

        let android = classify_usb_interface("usb0", Ipv4Addr::new(192, 168, 42, 129))
            .expect("Android USB tethering");
        assert!(android.is_routable_tether);

        let ncm = classify_usb_interface("en2", Ipv4Addr::new(169, 254, 239, 39))
            .expect("macOS USB-NCM");
        assert_eq!(ncm.kind, "USB-NCM");
        assert!(!ncm.is_routable_tether);

        assert!(classify_usb_interface("en0", Ipv4Addr::new(192, 168, 0, 101)).is_none());
        assert!(classify_usb_interface("feth2572", Ipv4Addr::new(10, 87, 117, 36)).is_none());
    }

    #[test]
    fn decode_input_payload_accepts_raw_json_wrapped_json_and_bincode() {
        use ar_protocol::input::{ButtonAction, MouseButton, Shortcut};

        let raw = br#"{"mouse_move_rel":{"dx":0.05,"dy":-0.03}}"#;
        assert!(matches!(
            decode_input_payload(raw),
            Some(InputEvent::MouseMoveRel { .. })
        ));

        let wrapped =
            br#"{"type":"input","event":{"mouse_button":{"button":"left","action":"down"}}}"#;
        assert_eq!(
            decode_input_payload(wrapped),
            Some(InputEvent::MouseButton {
                button: MouseButton::Left,
                action: ButtonAction::Down,
            })
        );

        let bin = ar_protocol::encode(&InputEvent::Shortcut(Shortcut::Copy)).unwrap();
        assert_eq!(
            decode_input_payload(&bin),
            Some(InputEvent::Shortcut(Shortcut::Copy))
        );
    }
}
