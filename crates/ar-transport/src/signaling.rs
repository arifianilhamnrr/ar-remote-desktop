//! Local signaling server (HTTP + WebSocket) for the LAN host.
//!
//! Media itself travels over WebRTC/DTLS-SRTP. Both pairing (`/pair`, `/pair/qr`)
//! and WebSocket signaling (`/signal?token=...`) enforce authentication per
//! `docs/GUIDELINES.md` so no unauthenticated device on LAN can view or control
//! the host screen.

use crate::TransportError;
use ar_protocol::pairing::{
    new_ephemeral_token, now_ms, PairingRequest, PairingResult, PairingSession,
};
use ar_protocol::signaling::SignalingMessage;
use ar_protocol::PROTOCOL_VERSION;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Query, State};
use axum::http::StatusCode;
use axum::response::IntoResponse;
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use tokio::sync::{mpsc, watch, Mutex};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct QrPairRequest {
    pub version: u8,
    pub qr_token: String,
    pub client_pubkey: String,
    pub nonce: String,
}

#[derive(Debug, Deserialize)]
pub struct SignalQuery {
    pub token: Option<String>,
}

#[derive(Clone)]
pub struct SignalingState {
    /// Single-use host-side pairing session (QR token + 6-digit PIN).
    pub pairing: Arc<Mutex<PairingSession>>,
    /// Optional reusable permanent access password (for unattended/broken-screen login).
    pub permanent_password: Arc<Mutex<Option<String>>>,
    /// Public keys of paired clients (TOFU trust store).
    pub trusted: Arc<Mutex<HashSet<String>>>,
    /// Active session tokens authorized to open `/signal`.
    pub valid_tokens: Arc<Mutex<HashSet<String>>>,
    /// One outbound channel per connected WebSocket client.
    pub clients: Arc<Mutex<HashMap<String, mpsc::UnboundedSender<SignalingMessage>>>>,
    /// Client -> host messages are forwarded here.
    pub host_tx: mpsc::UnboundedSender<SignalingMessage>,
}

impl SignalingState {
    pub fn new(pairing: PairingSession) -> (Self, mpsc::UnboundedReceiver<SignalingMessage>) {
        Self::new_with_password(pairing, None)
    }

    pub fn new_with_password(
        pairing: PairingSession,
        permanent_password: Option<String>,
    ) -> (Self, mpsc::UnboundedReceiver<SignalingMessage>) {
        let (host_tx, host_rx) = mpsc::unbounded_channel();
        let cleaned = permanent_password
            .map(|s| s.trim().to_owned())
            .filter(|s| s.len() >= 4);
        (
            Self {
                pairing: Arc::new(Mutex::new(pairing)),
                permanent_password: Arc::new(Mutex::new(cleaned)),
                trusted: Arc::new(Mutex::new(HashSet::new())),
                valid_tokens: Arc::new(Mutex::new(HashSet::new())),
                clients: Arc::new(Mutex::new(HashMap::new())),
                host_tx,
            },
            host_rx,
        )
    }

    pub async fn set_permanent_password(&self, password: Option<String>) {
        let cleaned = password
            .map(|s| s.trim().to_owned())
            .filter(|s| s.len() >= 4);
        *self.permanent_password.lock().await = cleaned;
    }

    /// Send a signaling message to every connected client.
    pub async fn broadcast(&self, message: SignalingMessage) {
        let clients = self.clients.lock().await;
        for tx in clients.values() {
            let _ = tx.send(message.clone());
        }
    }

    pub async fn trusted_devices(&self) -> Vec<String> {
        self.trusted.lock().await.iter().cloned().collect()
    }

    pub async fn is_token_valid(&self, token: &str) -> bool {
        if token.is_empty() {
            return false;
        }
        self.valid_tokens.lock().await.contains(token)
    }

    /// Revoke all active tokens and drop active WS clients (Host Kill-Switch).
    pub async fn revoke_all(&self) {
        self.valid_tokens.lock().await.clear();
        self.clients.lock().await.clear();
    }
}

pub fn router(state: SignalingState) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/pair", post(pair))
        .route("/pair/qr", post(pair_with_qr))
        .route("/signal", get(signal_ws))
        .with_state(state)
}

pub async fn serve(state: SignalingState, addr: &str) -> Result<(), TransportError> {
    let (_tx, rx) = watch::channel(false);
    serve_with_shutdown(state, addr, rx).await
}

pub async fn serve_with_shutdown(
    state: SignalingState,
    addr: &str,
    mut shutdown_rx: watch::Receiver<bool>,
) -> Result<(), TransportError> {
    let listener = tokio::net::TcpListener::bind(addr)
        .await
        .map_err(|e| TransportError::Signaling(format!("bind {addr}: {e}")))?;
    axum::serve(listener, router(state))
        .with_graceful_shutdown(async move {
            while !*shutdown_rx.borrow() {
                if shutdown_rx.changed().await.is_err() {
                    break;
                }
            }
        })
        .await
        .map_err(|e| TransportError::Signaling(e.to_string()))
}

async fn health() -> Json<serde_json::Value> {
    Json(json!({
        "ok": true,
        "service": "ar-signaling",
        "protocol_version": PROTOCOL_VERSION,
    }))
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

/// Verify either the reusable permanent access password (if enabled on the Host)
/// OR the single-use 6-digit ephemeral PIN, register the client pubkey, and
/// issue a session token authorized for `/signal?token=...`.
pub async fn pair(
    State(state): State<SignalingState>,
    Json(request): Json<PairingRequest>,
) -> Result<Json<PairingResult>, StatusCode> {
    if request.version != PROTOCOL_VERSION {
        return Err(StatusCode::BAD_REQUEST);
    }
    let secret = request.pin.trim();
    if secret.len() < 4 {
        return Err(StatusCode::UNAUTHORIZED);
    }

    // 1. Check permanent unattended-access password first (reusable, never expires).
    let permanent_match = {
        let guard = state.permanent_password.lock().await;
        guard
            .as_deref()
            .is_some_and(|pw| !pw.is_empty() && constant_time_eq(secret.as_bytes(), pw.as_bytes()))
    };
    if permanent_match {
        let session_token = new_ephemeral_token();
        let expires_at_ms = now_ms().saturating_add(86_400_000); // 24 hours
        state.trusted.lock().await.insert(request.client_pubkey);
        state
            .valid_tokens
            .lock()
            .await
            .insert(session_token.clone());
        return Ok(Json(PairingResult {
            accepted: true,
            session_token: Some(session_token),
            cert_fingerprint: None,
            expires_at_ms,
        }));
    }

    // 2. Fallback to single-use 6-digit ephemeral PIN.
    let mut session = state.pairing.lock().await;
    session
        .consume(secret, now_ms())
        .map_err(|_| StatusCode::UNAUTHORIZED)?;
    let token = session.token.clone();
    let expires_at_ms = session.expires_at_ms();
    drop(session);

    state.trusted.lock().await.insert(request.client_pubkey);
    state.valid_tokens.lock().await.insert(token.clone());

    Ok(Json(PairingResult {
        accepted: true,
        session_token: Some(token),
        cert_fingerprint: None,
        expires_at_ms,
    }))
}

/// 1-step QR code pairing: client scanned the physical QR code on the laptop
/// screen carrying the 128-bit ephemeral `qr_token`.
pub async fn pair_with_qr(
    State(state): State<SignalingState>,
    Json(request): Json<QrPairRequest>,
) -> Result<Json<PairingResult>, StatusCode> {
    if request.version != PROTOCOL_VERSION {
        return Err(StatusCode::BAD_REQUEST);
    }
    let mut session = state.pairing.lock().await;
    let now = now_ms();
    if session.used || now >= session.expires_at_ms() || request.qr_token != session.token {
        return Err(StatusCode::UNAUTHORIZED);
    }
    session.used = true;
    let expires_at_ms = session.expires_at_ms();
    drop(session);

    // Issue a fresh session token distinct from the one-time QR token.
    let session_token = new_ephemeral_token();
    state.trusted.lock().await.insert(request.client_pubkey);
    state
        .valid_tokens
        .lock()
        .await
        .insert(session_token.clone());

    Ok(Json(PairingResult {
        accepted: true,
        session_token: Some(session_token),
        cert_fingerprint: None,
        expires_at_ms,
    }))
}

async fn signal_ws(
    State(state): State<SignalingState>,
    Query(query): Query<SignalQuery>,
    ws: Result<WebSocketUpgrade, axum::extract::ws::rejection::WebSocketUpgradeRejection>,
) -> Result<impl IntoResponse, StatusCode> {
    let token = query.token.unwrap_or_default();
    if !state.is_token_valid(&token).await {
        return Err(StatusCode::UNAUTHORIZED);
    }
    let ws = ws.map_err(|_| StatusCode::UPGRADE_REQUIRED)?;
    Ok(ws.on_upgrade(move |socket| handle_socket(socket, state)))
}

async fn handle_socket(mut socket: WebSocket, state: SignalingState) {
    let client_id = uuid::Uuid::new_v4().to_string();
    let (tx, mut rx) = mpsc::unbounded_channel::<SignalingMessage>();
    state.clients.lock().await.insert(client_id.clone(), tx);

    loop {
        tokio::select! {
            incoming = socket.recv() => {
                match incoming {
                    Some(Ok(Message::Text(text))) => {
                        match serde_json::from_str::<SignalingMessage>(&text) {
                            Ok(message) => {
                                let _ = state.host_tx.send(message);
                            }
                            Err(err) => {
                                tracing::warn!("ignored malformed signaling message: {err}");
                            }
                        }
                    }
                    Some(Ok(Message::Close(_))) | None => break,
                    _ => {}
                }
            }
            outgoing = rx.recv() => {
                match outgoing {
                    Some(message) => {
                        let text = serde_json::to_string(&message).unwrap_or_default();
                        if socket.send(Message::Text(text.into())).await.is_err() {
                            break;
                        }
                    }
                    None => break,
                }
            }
        }
    }
    state.clients.lock().await.remove(&client_id);
}

#[cfg(test)]
mod tests {
    use super::*;
    use ar_protocol::pairing::PairingSession;

    fn state() -> SignalingState {
        let session = PairingSession::new("token-1".into(), "123456".into(), 60_000);
        SignalingState::new(session).0
    }

    fn request(pin: &str) -> PairingRequest {
        PairingRequest {
            version: PROTOCOL_VERSION,
            pin: pin.into(),
            client_pubkey: "iphone-pubkey".into(),
            nonce: "nonce".into(),
        }
    }

    #[tokio::test]
    async fn health_reports_protocol() {
        let response = health().await;
        assert_eq!(response.0["ok"], true);
        assert_eq!(response.0["protocol_version"], PROTOCOL_VERSION);
    }

    #[tokio::test]
    async fn valid_pin_pairs_and_registers_device() {
        let state = state();
        let result = pair(State(state.clone()), Json(request("123456")))
            .await
            .unwrap();
        assert!(result.accepted);
        assert_eq!(result.session_token.as_deref(), Some("token-1"));
        assert!(state.is_token_valid("token-1").await);
        assert_eq!(state.trusted_devices().await, vec!["iphone-pubkey"]);
    }

    #[tokio::test]
    async fn valid_qr_token_pairs_once_and_issues_signal_token() {
        let state = state();
        let req = QrPairRequest {
            version: PROTOCOL_VERSION,
            qr_token: "token-1".into(),
            client_pubkey: "iphone-qr".into(),
            nonce: "n1".into(),
        };
        let result = pair_with_qr(State(state.clone()), Json(req.clone()))
            .await
            .unwrap();
        assert!(result.accepted);
        let issued = result.session_token.as_deref().unwrap();
        assert!(state.is_token_valid(issued).await);
        assert!(!state.is_token_valid("bogus").await);
        // Replay must fail.
        assert!(pair_with_qr(State(state), Json(req)).await.is_err());
    }

    #[tokio::test]
    async fn wrong_pin_and_replay_are_rejected() {
        let state = state();
        assert!(pair(State(state.clone()), Json(request("000000")))
            .await
            .is_err());
        assert!(pair(State(state.clone()), Json(request("123456")))
            .await
            .is_ok());
        assert!(pair(State(state), Json(request("123456"))).await.is_err());
    }

    #[tokio::test]
    async fn broadcast_reaches_all_clients() {
        let state = state();
        let (tx, mut rx) = mpsc::unbounded_channel();
        state
            .clients
            .lock()
            .await
            .insert("client".into(), tx);
        state
            .broadcast(SignalingMessage::Ping { nonce: 7 })
            .await;
        assert!(matches!(
            rx.recv().await,
            Some(SignalingMessage::Ping { nonce: 7 })
        ));
    }

    #[tokio::test]
    async fn permanent_password_is_reusable_and_preserves_onetime_pin() {
        let session = PairingSession::new("token-1".into(), "123456".into(), 60_000);
        let (state, _rx) =
            SignalingState::new_with_password(session, Some("2743426".into()));

        // Wrong password rejected.
        assert!(pair(State(state.clone()), Json(request("9999999")))
            .await
            .is_err());

        // Permanent password succeeds repeatedly without consuming one-time PIN.
        let r1 = pair(State(state.clone()), Json(request("2743426")))
            .await
            .unwrap();
        let r2 = pair(State(state.clone()), Json(request("2743426")))
            .await
            .unwrap();
        assert!(r1.accepted && r2.accepted);
        let t1 = r1.session_token.as_deref().unwrap();
        let t2 = r2.session_token.as_deref().unwrap();
        assert_ne!(t1, t2);
        assert!(state.is_token_valid(t1).await);
        assert!(state.is_token_valid(t2).await);

        // One-time 6-digit PIN still works once!
        assert!(pair(State(state.clone()), Json(request("123456")))
            .await
            .is_ok());
        assert!(pair(State(state), Json(request("123456"))).await.is_err());
    }
}
