//! Client side of LAN pairing: talks to the host's `/pair` (PIN) or `/pair/qr`
//! (1-tap scanned QR secret) endpoint using the IP carried in the QR payload.

use crate::signaling::QrPairRequest;
use crate::TransportError;
use ar_protocol::pairing::{PairingRequest, PairingResult, QrPayload};
use ar_protocol::PROTOCOL_VERSION;

/// POST the 6-digit PIN and the client public key to the host.
pub fn pair_with_host(
    qr: &QrPayload,
    pin: &str,
    client_pubkey: &str,
) -> Result<PairingResult, TransportError> {
    if pin.len() != 6 || !pin.chars().all(|c| c.is_ascii_digit()) {
        return Err(TransportError::Signaling("PIN must be 6 digits".into()));
    }
    let ip = qr
        .ips
        .first()
        .ok_or_else(|| TransportError::Signaling("QR payload has no host address".into()))?;
    pair_with_pin_at(ip, qr.port, pin, client_pubkey)
}

/// Pair directly with an IP + port + 6-digit PIN (used for mDNS-discovered hosts
/// or manual IP entry without scanning a QR code).
pub fn pair_with_pin_at(
    ip: &str,
    port: u16,
    pin: &str,
    client_pubkey: &str,
) -> Result<PairingResult, TransportError> {
    if pin.len() != 6 || !pin.chars().all(|c| c.is_ascii_digit()) {
        return Err(TransportError::Signaling("PIN must be 6 digits".into()));
    }
    let url = format!("http://{ip}:{port}/pair");
    let request = PairingRequest {
        version: PROTOCOL_VERSION,
        pin: pin.to_owned(),
        client_pubkey: client_pubkey.to_owned(),
        nonce: uuid::Uuid::new_v4().simple().to_string(),
    };
    post_pairing_json(&url, &request)
}

/// 1-step QR pairing: exchanges the one-time `token` embedded in the physical
/// QR code for a signaling session token — no manual PIN entry required.
pub fn pair_with_qr_payload(
    qr: &QrPayload,
    client_pubkey: &str,
) -> Result<PairingResult, TransportError> {
    let ip = qr
        .ips
        .first()
        .ok_or_else(|| TransportError::Signaling("QR payload has no host address".into()))?;
    let url = format!("http://{ip}:{}/pair/qr", qr.port);
    let request = QrPairRequest {
        version: PROTOCOL_VERSION,
        qr_token: qr.token.clone(),
        client_pubkey: client_pubkey.to_owned(),
        nonce: uuid::Uuid::new_v4().simple().to_string(),
    };
    post_pairing_json(&url, &request)
}

fn post_pairing_json<T: serde::Serialize>(
    url: &str,
    body_json: &T,
) -> Result<PairingResult, TransportError> {
    let mut response = ureq::post(url)
        .send_json(body_json)
        .map_err(|e| TransportError::Signaling(format!("pair request failed: {e}")))?;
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
