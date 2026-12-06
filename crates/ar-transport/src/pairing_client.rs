//! Client side of LAN pairing: talks to the host's `/pair` (PIN) or `/pair/qr`
//! (1-tap scanned QR secret) endpoint with a fast per-IP timeout and automatic
//! fallback across all IPs carried in the QR payload.

use crate::signaling::QrPairRequest;
use crate::TransportError;
use ar_protocol::pairing::{PairingRequest, PairingResult, QrPayload};
use ar_protocol::PROTOCOL_VERSION;
use std::time::Duration;

const PAIR_TIMEOUT: Duration = Duration::from_secs(4);

fn validate_secret(secret: &str) -> Result<&str, TransportError> {
    let trimmed = secret.trim();
    if trimmed.len() < 4 || trimmed.len() > 64 {
        return Err(TransportError::Signaling(
            "Password / PIN must be 4..=64 characters".into(),
        ));
    }
    Ok(trimmed)
}

/// POST the 6-digit PIN or permanent access password and the client public key
/// to the host, trying each IP in the QR payload in order until one responds.
pub fn pair_with_host(
    qr: &QrPayload,
    pin: &str,
    client_pubkey: &str,
) -> Result<PairingResult, TransportError> {
    let secret = validate_secret(pin)?;
    if qr.ips.is_empty() {
        return Err(TransportError::Signaling(
            "QR payload has no host address".into(),
        ));
    }
    let mut last_err = TransportError::Signaling("no reachable host IP".into());
    for ip in &qr.ips {
        match pair_with_pin_at(ip, qr.port, secret, client_pubkey) {
            Ok(result) => return Ok(result),
            Err(err) => last_err = err,
        }
    }
    Err(last_err)
}

/// Pair directly with an IP + port + 6-digit PIN or permanent password
/// (used for mDNS/Bonjour-discovered hosts or manual IP entry).
pub fn pair_with_pin_at(
    ip: &str,
    port: u16,
    pin: &str,
    client_pubkey: &str,
) -> Result<PairingResult, TransportError> {
    let secret = validate_secret(pin)?;
    let url = format!("http://{ip}:{port}/pair");
    let request = PairingRequest {
        version: PROTOCOL_VERSION,
        pin: secret.to_owned(),
        client_pubkey: client_pubkey.to_owned(),
        nonce: uuid::Uuid::new_v4().simple().to_string(),
    };
    post_pairing_json(&url, &request)
}

/// 1-step QR pairing: exchanges the one-time `token` embedded in the physical
/// QR code for a signaling session token — tries every IP in `qr.ips` with a
/// 4-second timeout so a dead secondary interface never blocks pairing.
pub fn pair_with_qr_payload(
    qr: &QrPayload,
    client_pubkey: &str,
) -> Result<PairingResult, TransportError> {
    if qr.ips.is_empty() {
        return Err(TransportError::Signaling(
            "QR payload has no host address".into(),
        ));
    }
    let request = QrPairRequest {
        version: PROTOCOL_VERSION,
        qr_token: qr.token.clone(),
        client_pubkey: client_pubkey.to_owned(),
        nonce: uuid::Uuid::new_v4().simple().to_string(),
    };
    let mut last_err = TransportError::Signaling("no reachable host IP".into());
    for ip in &qr.ips {
        let url = format!("http://{ip}:{}/pair/qr", qr.port);
        match post_pairing_json(&url, &request) {
            Ok(result) => return Ok(result),
            Err(err) => last_err = err,
        }
    }
    Err(last_err)
}

fn post_pairing_json<T: serde::Serialize>(
    url: &str,
    body_json: &T,
) -> Result<PairingResult, TransportError> {
    let agent = ureq::Agent::config_builder()
        .timeout_global(Some(PAIR_TIMEOUT))
        .build()
        .new_agent();
    let mut response = agent
        .post(url)
        .send_json(body_json)
        .map_err(|e| TransportError::Signaling(format!("pair request to {url} failed: {e}")))?;
    let body = response
        .body_mut()
        .read_to_string()
        .map_err(|e| TransportError::Signaling(format!("pair response read failed: {e}")))?;
    serde_json::from_str::<PairingResult>(&body)
        .map_err(|e| TransportError::Signaling(format!("invalid pair response: {e}")))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn qr() -> QrPayload {
        QrPayload {
            version: 1,
            ips: vec!["127.0.0.1".into()],
            port: 7878,
            host_id: "AR-HACKINTOSH".into(),
            token: "tok".into(),
            fingerprint: "fp".into(),
        }
    }

    #[test]
    fn rejects_malformed_pin_without_network() {
        let result = pair_with_host(&qr(), "abc", "pubkey");
        assert!(matches!(result, Err(TransportError::Signaling(_))));
    }
}
