//! End-to-end pairing & signaling auth tests: real HTTP server + real client.

use ar_protocol::pairing::{PairingSession, QrPayload};
use ar_transport::pairing_client::{pair_with_host, pair_with_qr_payload};
use ar_transport::signaling::{router, SignalingState};
use std::time::Duration;

#[tokio::test]
async fn pair_over_http_succeeds_and_rejects_replay() {
    let session = PairingSession::new("token-e2e".into(), "123456".into(), 60_000);
    let (state, _host_rx) = SignalingState::new(session);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind ephemeral port");
    let port = listener.local_addr().expect("local addr").port();
    tokio::spawn(async move {
        let _ = axum::serve(listener, router(state)).await;
    });

    let qr = QrPayload {
        version: 1,
        ips: vec!["127.0.0.1".into()],
        port,
        host_id: "TEST-HOST".into(),
        token: "token-e2e".into(),
        fingerprint: "fp".into(),
    };

    // Unauthenticated /signal must be rejected with 401.
    let unauth_status = tokio::task::spawn_blocking(move || {
        ureq::get(&format!("http://127.0.0.1:{port}/signal"))
            .config()
            .http_status_as_error(false)
            .build()
            .call()
            .expect("http get")
            .status()
            .as_u16()
    })
    .await
    .expect("join");
    assert_eq!(unauth_status, 401, "/signal without token must return 401");

    let first = tokio::task::spawn_blocking({
        let qr = qr.clone();
        move || pair_with_host(&qr, "123456", "client-pubkey")
    })
    .await
    .expect("join");
    let result = first.expect("first pairing must succeed");
    assert!(result.accepted);
    assert_eq!(result.session_token.as_deref(), Some("token-e2e"));

    let replay = tokio::task::spawn_blocking(move || pair_with_host(&qr, "123456", "client-pubkey"))
        .await
        .expect("join");
    assert!(replay.is_err(), "single-use PIN must reject replay");

    tokio::time::sleep(Duration::from_millis(20)).await;
}

#[tokio::test]
async fn qr_token_pairing_succeeds_once_and_issues_signal_token() {
    let session = PairingSession::new("qr-secret-42".into(), "654321".into(), 60_000);
    let (state, _host_rx) = SignalingState::new(session);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind ephemeral port");
    let port = listener.local_addr().expect("local addr").port();
    let state_check = state.clone();
    tokio::spawn(async move {
        let _ = axum::serve(listener, router(state)).await;
    });

    let qr = QrPayload {
        version: 1,
        ips: vec!["127.0.0.1".into()],
        port,
        host_id: "TEST-HOST".into(),
        token: "qr-secret-42".into(),
        fingerprint: "fp".into(),
    };

    let res = tokio::task::spawn_blocking({
        let qr = qr.clone();
        move || pair_with_qr_payload(&qr, "iphone-pubkey")
    })
    .await
    .expect("join")
    .expect("qr pair must succeed");
    assert!(res.accepted);
    let token = res.session_token.expect("session token");
    assert!(state_check.is_token_valid(&token).await);

    let replay = tokio::task::spawn_blocking(move || pair_with_qr_payload(&qr, "iphone-pubkey"))
        .await
        .expect("join");
    assert!(replay.is_err(), "single-use QR token must reject replay");
}
