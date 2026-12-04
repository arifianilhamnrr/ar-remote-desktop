use crate::error::ProtocolError;
use serde::{Deserialize, Serialize};
use std::time::{SystemTime, UNIX_EPOCH};

pub const QR_VERSION: u8 = 1;
pub const DEFAULT_PAIRING_TTL_MS: u64 = 300_000;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QrPayload {
    pub version: u8,
    /// Multiple IPs in case the host has both Wi-Fi and USB tethering.
    pub ips: Vec<String>,
    pub port: u16,
    pub host_id: String,
    /// Ephemeral, single-use token.
    pub token: String,
    /// Prefix of the SHA-256 host certificate fingerprint (TOFU).
    pub fingerprint: String,
}

impl QrPayload {
    pub fn to_uri(&self) -> String {
        let ips = pct_encode(&self.ips.join(","));
        format!(
            "arremote://pair?v={}&ip={}&port={}&id={}&tok={}&fp={}",
            self.version,
            ips,
            self.port,
            pct_encode(&self.host_id),
            pct_encode(&self.token),
            pct_encode(&self.fingerprint)
        )
    }

    pub fn from_uri(uri: &str) -> Result<Self, ProtocolError> {
        let rest = uri
            .strip_prefix("arremote://pair?")
            .ok_or_else(|| ProtocolError::InvalidQrPayload("missing arremote://pair? prefix".into()))?;
        let mut fields = std::collections::HashMap::new();
        for pair in rest.split('&') {
            let mut kv = pair.splitn(2, '=');
            let key = kv.next().unwrap_or_default();
            let value = kv.next().unwrap_or_default();
            fields.insert(key, pct_decode(value)?);
        }
        let get = |key: &str| -> Result<String, ProtocolError> {
            fields
                .get(key)
                .cloned()
                .ok_or_else(|| ProtocolError::InvalidQrPayload(format!("missing field: {key}")))
        };
        let version = get("v")?
            .parse::<u8>()
            .map_err(|_| ProtocolError::InvalidQrPayload("invalid version".into()))?;
        if version != QR_VERSION {
            return Err(ProtocolError::UnsupportedVersion(version));
        }
        let port = get("port")?
            .parse::<u16>()
            .map_err(|_| ProtocolError::InvalidQrPayload("invalid port".into()))?;
        let ips: Vec<String> = get("ip")?
            .split(',')
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .collect();
        if ips.is_empty() {
            return Err(ProtocolError::InvalidQrPayload("no host address".into()));
        }
        Ok(Self {
            version,
            ips,
            port,
            host_id: get("id")?,
            token: get("tok")?,
            fingerprint: get("fp")?,
        })
    }
}

fn pct_encode(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for byte in input.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~') {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

fn pct_decode(input: &str) -> Result<String, ProtocolError> {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if i + 2 >= bytes.len() {
                return Err(ProtocolError::InvalidQrPayload("truncated percent escape".into()));
            }
            let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).map_err(|_| {
                ProtocolError::InvalidQrPayload("invalid percent escape".into())
            })?;
            let byte = u8::from_str_radix(hex, 16)
                .map_err(|_| ProtocolError::InvalidQrPayload("invalid percent escape".into()))?;
            out.push(byte);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out)
        .map_err(|_| ProtocolError::InvalidQrPayload("payload is not UTF-8".into()))
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PairingRequest {
    pub version: u8,
    pub pin: String,
    pub client_pubkey: String,
    pub nonce: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PairingResult {
    pub accepted: bool,
    pub session_token: Option<String>,
    pub cert_fingerprint: Option<String>,
    pub expires_at_ms: u64,
}

/// Short-lived pairing state held by the host. A token is single use.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PairingSession {
    pub token: String,
    pub pin: String,
    pub created_at_ms: u64,
    pub ttl_ms: u64,
    pub used: bool,
}

impl PairingSession {
    pub fn new(token: String, pin: String, ttl_ms: u64) -> Self {
        Self {
            token,
            pin,
            created_at_ms: now_ms(),
            ttl_ms,
            used: false,
        }
    }

    pub fn expires_at_ms(&self) -> u64 {
        self.created_at_ms.saturating_add(self.ttl_ms)
    }

    pub fn is_valid(&self, now: u64) -> bool {
        !self.used && now < self.expires_at_ms()
    }

    /// Verify PIN and consume the session in one step (replay-safe).
    pub fn consume(&mut self, pin: &str, now: u64) -> Result<(), ProtocolError> {
        if self.used {
            return Err(ProtocolError::PairingConsumed);
        }
        if now >= self.expires_at_ms() {
            return Err(ProtocolError::PairingExpired);
        }
        if pin != self.pin {
            return Err(ProtocolError::InvalidPin("PIN mismatch".into()));
        }
        self.used = true;
        Ok(())
    }
}

pub fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or_default()
}

/// Derive a 6-digit PIN from random bytes. Kept pure so it is unit-testable.
pub fn pin_from_bytes(bytes: &[u8]) -> String {
    let mut acc: u64 = 0xcbf29ce484222325;
    for byte in bytes {
        acc ^= *byte as u64;
        acc = acc.wrapping_mul(0x100000001b3);
    }
    format!("{:06}", acc % 1_000_000)
}

pub fn new_ephemeral_token() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

pub fn new_pin() -> String {
    pin_from_bytes(uuid::Uuid::new_v4().as_bytes())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn qr_uri_round_trip() {
        let qr = QrPayload {
            version: QR_VERSION,
            ips: vec!["192.168.1.15".into(), "10.7.0.1".into()],
            port: 7878,
            host_id: "AR-HACKINTOSH".into(),
            token: "a b&c".into(),
            fingerprint: "9f2a…".into(),
        };
        let uri = qr.to_uri();
        assert!(uri.starts_with("arremote://pair?v=1&"));
        assert_eq!(QrPayload::from_uri(&uri).unwrap(), qr);
    }

    #[test]
    fn pairing_session_expires_and_is_single_use() {
        let mut session = PairingSession::new("tok".into(), "123456".into(), 1_000);
        assert!(session.is_valid(session.created_at_ms + 999));
        assert!(session.consume("000000", session.created_at_ms).is_err());
        assert!(session.consume("123456", session.created_at_ms).is_ok());
        assert_eq!(
            session.consume("123456", session.created_at_ms),
            Err(ProtocolError::PairingConsumed)
        );
        let mut expired = PairingSession::new("tok".into(), "123456".into(), 1_000);
        assert_eq!(
            expired.consume("123456", expired.expires_at_ms()),
            Err(ProtocolError::PairingExpired)
        );
    }

    #[test]
    fn pin_is_six_digits() {
        let pin = new_pin();
        assert_eq!(pin.len(), 6);
        assert!(pin.chars().all(|c| c.is_ascii_digit()));
    }
}
