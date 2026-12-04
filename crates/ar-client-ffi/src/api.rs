//! DTOs and functions exposed to Dart via `flutter_rust_bridge` v2.
//!
//! Keep DTOs flat and simple: no protocol types cross the FFI boundary.

use ar_protocol::pairing::{PairingResult, QrPayload};
use ar_protocol::{decode, encode, SessionConfig, Telemetry};
use ar_transport::discovery::DiscoveryRecord;
use ar_transport::mdns::MdnsDiscovery;
use ar_transport::pairing_client::{
    pair_with_host as pair_over_http, pair_with_pin_at, pair_with_qr_payload,
};
use ar_transport::{LoopbackTransport, MediaTransport};
use flutter_rust_bridge::frb;
use serde::{Deserialize, Serialize};
use std::time::Duration;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HealthReportDto {
    pub ok: bool,
    pub version: String,
    pub protocol_version: u8,
    pub target_os: String,
    pub default_config: SessionConfigDto,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionConfigDto {
    pub width: u32,
    pub height: u32,
    pub fps: u8,
    pub video_bitrate_kbps: u32,
    pub audio_bitrate_kbps: u32,
    pub audio_frame_ms: u8,
    pub prefer_hw_encoder: bool,
    pub capture_window_id: Option<String>,
    pub monitor_index: u8,
}

impl From<SessionConfig> for SessionConfigDto {
    fn from(value: SessionConfig) -> Self {
        Self {
            width: value.width,
            height: value.height,
            fps: value.fps,
            video_bitrate_kbps: value.video_bitrate_kbps,
            audio_bitrate_kbps: value.audio_bitrate_kbps,
            audio_frame_ms: value.audio_frame_ms,
            prefer_hw_encoder: value.prefer_hw_encoder,
            capture_window_id: value.capture_window_id,
            monitor_index: value.monitor_index,
        }
    }
}

impl TryFrom<SessionConfigDto> for SessionConfig {
    type Error = String;

    fn try_from(value: SessionConfigDto) -> Result<Self, Self::Error> {
        let config = Self {
            width: value.width,
            height: value.height,
            fps: value.fps,
            video_bitrate_kbps: value.video_bitrate_kbps,
            audio_bitrate_kbps: value.audio_bitrate_kbps,
            audio_frame_ms: value.audio_frame_ms,
            prefer_hw_encoder: value.prefer_hw_encoder,
            capture_window_id: value.capture_window_id,
            monitor_index: value.monitor_index,
        };
        config.validate().map_err(|e| e.to_string())?;
        Ok(config)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct QrPayloadDto {
    pub version: u8,
    pub ips: Vec<String>,
    pub port: u16,
    pub host_id: String,
    pub token: String,
    pub fingerprint: String,
    pub uri: String,
}

impl From<QrPayload> for QrPayloadDto {
    fn from(value: QrPayload) -> Self {
        let uri = value.to_uri();
        Self {
            version: value.version,
            ips: value.ips,
            port: value.port,
            host_id: value.host_id,
            token: value.token,
            fingerprint: value.fingerprint,
            uri,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TelemetryDto {
    pub capture_fps: f32,
    pub encode_fps: f32,
    pub bitrate_kbps: u32,
    pub cpu_percent: f32,
    pub rtt_ms: u16,
    pub encoder_badge: String,
}

impl From<Telemetry> for TelemetryDto {
    fn from(value: Telemetry) -> Self {
        Self {
            capture_fps: value.capture_fps,
            encode_fps: value.encode_fps,
            bitrate_kbps: value.bitrate_kbps,
            cpu_percent: value.cpu_percent,
            rtt_ms: value.rtt_ms,
            encoder_badge: value.encoder_mode.badge().to_owned(),
        }
    }
}

/// Called by the Flutter home screen to prove the bridge is alive.
#[frb(sync)]
pub fn health_check() -> HealthReportDto {
    HealthReportDto {
        ok: true,
        version: env!("CARGO_PKG_VERSION").to_owned(),
        protocol_version: ar_protocol::PROTOCOL_VERSION,
        target_os: std::env::consts::OS.to_owned(),
        default_config: SessionConfig::default().into(),
    }
}

#[frb(sync)]
pub fn default_session_config() -> SessionConfigDto {
    SessionConfig::default().into()
}

#[frb(sync)]
pub fn software_session_config() -> SessionConfigDto {
    ar_protocol::SessionConfig::software_budget().into()
}

/// Validate a config edited in the UI before it is sent to the host.
#[frb(sync)]
pub fn validate_session_config(config: SessionConfigDto) -> Result<(), String> {
    SessionConfig::try_from(config).map(|_| ())
}

/// Parse the URI carried by a scanned QR code.
#[frb(sync)]
pub fn decode_pairing_uri(uri: String) -> Result<QrPayloadDto, String> {
    QrPayload::from_uri(&uri)
        .map(QrPayloadDto::from)
        .map_err(|e| e.to_string())
}

/// Build the compact URI the host displays as a QR code.
#[frb(sync)]
pub fn encode_pairing_uri(payload: QrPayloadDto) -> Result<String, String> {
    let payload = QrPayload {
        version: payload.version,
        ips: payload.ips,
        port: payload.port,
        host_id: payload.host_id,
        token: payload.token,
        fingerprint: payload.fingerprint,
    };
    Ok(payload.to_uri())
}

/// In-process transport sanity check; does not open sockets or encode video.
#[frb(sync)]
pub fn loopback_self_test() -> Result<TelemetryDto, String> {
    let mut transport = LoopbackTransport::new(4);
    transport
        .connect(&SessionConfig::default())
        .map_err(|e| e.to_string())?;
    let telemetry = Telemetry {
        capture_fps: 30.0,
        encode_fps: 30.0,
        encoder_mode: ar_protocol::EncoderMode::SoftwareFast,
        ..Telemetry::default()
    };
    transport
        .push_telemetry(telemetry)
        .map_err(|e| e.to_string())?;
    Ok(transport.latest_telemetry().cloned().unwrap().into())
}

/// Round-trip check used by the Fase 0 bridge test.
#[frb(sync)]
pub fn bincode_round_trip_ok() -> bool {
    let event = ar_protocol::InputEvent::MouseMoveAbs { x: 0.5, y: 0.25 };
    match encode(&event) {
        Ok(bytes) => decode::<ar_protocol::InputEvent>(&bytes) == Ok(event),
        Err(_) => false,
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairingResultDto {
    pub accepted: bool,
    pub session_token: Option<String>,
    pub cert_fingerprint: Option<String>,
    pub expires_at_ms: u64,
}

impl From<PairingResult> for PairingResultDto {
    fn from(value: PairingResult) -> Self {
        Self {
            accepted: value.accepted,
            session_token: value.session_token,
            cert_fingerprint: value.cert_fingerprint,
            expires_at_ms: value.expires_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DeviceDto {
    pub device_id: String,
    pub name: String,
    pub os_badge: String,
    pub addresses: Vec<String>,
    pub port: u16,
    pub paired: bool,
    pub rtt_ms: Option<u16>,
}

impl From<DiscoveryRecord> for DeviceDto {
    fn from(value: DiscoveryRecord) -> Self {
        Self {
            device_id: value.device.device_id,
            name: value.device.name,
            os_badge: value.device.os.badge().to_owned(),
            addresses: value.device.addresses,
            port: value.device.port,
            paired: value.paired,
            rtt_ms: value.rtt_ms,
        }
    }
}

/// Pair with a host discovered via QR code + PIN. Runs off the UI isolate.
pub async fn pair_with_host(
    uri: String,
    pin: String,
    pubkey: String,
) -> Result<PairingResultDto, String> {
    let qr = QrPayload::from_uri(&uri).map_err(|e| e.to_string())?;
    tokio::task::spawn_blocking(move || {
        pair_over_http(&qr, &pin, &pubkey)
            .map(PairingResultDto::from)
            .map_err(|e| e.to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}

/// 1-step QR pairing: uses the secret `tok` inside the scanned QR URI without
/// requiring manual 6-digit PIN entry.
pub async fn pair_with_qr(uri: String, pubkey: String) -> Result<PairingResultDto, String> {
    let qr = QrPayload::from_uri(&uri).map_err(|e| e.to_string())?;
    tokio::task::spawn_blocking(move || {
        pair_with_qr_payload(&qr, &pubkey)
            .map(PairingResultDto::from)
            .map_err(|e| e.to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Pair with a host discovered via mDNS or manual IP using its 6-digit PIN.
pub async fn pair_with_pin(
    ip: String,
    port: u16,
    pin: String,
    pubkey: String,
) -> Result<PairingResultDto, String> {
    tokio::task::spawn_blocking(move || {
        pair_with_pin_at(&ip, port, &pin, &pubkey)
            .map(PairingResultDto::from)
            .map_err(|e| e.to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Browse `_ar-remote._tcp.local.` for up to `timeout_ms` (off the UI isolate).
pub async fn discover_hosts(timeout_ms: u32) -> Vec<DeviceDto> {
    tokio::task::spawn_blocking(move || {
        match MdnsDiscovery::new() {
            Ok(discovery) => discovery
                .browse_once(Duration::from_millis(u64::from(timeout_ms)))
                .into_iter()
                .map(DeviceDto::from)
                .collect(),
            Err(_) => Vec::new(),
        }
    })
    .await
    .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn health_check_reports_protocol_one() {
        let report = health_check();
        assert!(report.ok);
        assert_eq!(report.protocol_version, ar_protocol::PROTOCOL_VERSION);
        assert_eq!(report.default_config.fps, 30);
    }

    #[test]
    fn config_validation_crosses_ffi() {
        let mut config = default_session_config();
        assert!(validate_session_config(config.clone()).is_ok());
        config.width = 10;
        assert!(validate_session_config(config).is_err());
    }

    #[test]
    fn pairing_uri_round_trip_crosses_ffi() {
        let payload = QrPayloadDto {
            version: ar_protocol::pairing::QR_VERSION,
            ips: vec!["192.168.1.15".into()],
            port: 7878,
            host_id: "AR-HACKINTOSH".into(),
            token: "tok".into(),
            fingerprint: "fp".into(),
            uri: String::new(),
        };
        let uri = encode_pairing_uri(payload.clone()).unwrap();
        let decoded = decode_pairing_uri(uri).unwrap();
        assert_eq!(decoded.host_id, payload.host_id);
        assert_eq!(decoded.ips, payload.ips);
    }

    #[test]
    fn self_test_and_protocol_round_trip() {
        assert_eq!(loopback_self_test().unwrap().capture_fps, 30.0);
        assert!(bincode_round_trip_ok());
    }
}
