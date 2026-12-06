//! Two real WebRTC peers in one process: Host-Offerer with H.264 video track,
//! Opus audio track, and 3 DataChannels over DTLS-SRTP.

use ar_transport::webrtc_transport::WebRtcPeer;
use std::time::Duration;

#[tokio::test]
async fn datachannel_and_av_tracks_round_trip_over_webrtc() {
    let mut host = WebRtcPeer::new().await.expect("host peer");
    host.create_channels().await.expect("host channels");
    host.add_video_track().await.expect("video track");
    host.add_audio_track().await.expect("audio track");

    let offer = host.create_offer().await.expect("offer");
    assert!(offer.contains("a=candidate"), "offer should include ICE candidates");
    assert!(offer.contains("H264/90000"), "offer must include H264 video");
    assert!(
        offer.contains("playout-delay"),
        "offer must advertise zero playout-delay RTP extension"
    );
    assert!(offer.contains("opus/48000/2"), "offer must include Opus stereo audio");

    let mut client = WebRtcPeer::new().await.expect("client peer");
    let answer = client.accept_offer(offer).await.expect("answer");
    host.accept_answer(answer).await.expect("set answer");

    assert!(
        host.wait_connected(Duration::from_secs(6)).await,
        "host peer must reach Connected state"
    );

    // Verify both video and audio sample writers accept negotiated payload types.
    let fake_idr = vec![0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xe0, 0x1f];
    host.write_video(fake_idr, Duration::from_millis(33))
        .await
        .expect("write_video with negotiated PT");
    let fake_opus = vec![0xf8, 0xff, 0xfe];
    host.write_audio(fake_opus, Duration::from_millis(20))
        .await
        .expect("write_audio with negotiated PT");

    // Verify DataChannel payload delivery.
    tokio::time::sleep(Duration::from_millis(400)).await;
    host.send("telemetry", b"hello-from-host".to_vec())
        .await
        .expect("send");

    let received = tokio::time::timeout(Duration::from_secs(6), async {
        loop {
            if let Some((label, data)) = client.recv(Duration::from_secs(5)).await {
                if label == "telemetry" {
                    return data;
                }
            }
        }
    })
    .await
    .expect("receive timeout");

    assert_eq!(received, b"hello-from-host");
    host.close().await;
    client.close().await;
}

#[tokio::test]
async fn video_streams_cleanly_even_when_answer_omits_playout_delay_extension() {
    let mut host = WebRtcPeer::new().await.expect("host peer");
    host.create_channels().await.expect("host channels");
    host.add_video_track().await.expect("video track");
    host.add_audio_track().await.expect("audio track");

    let offer = host.create_offer().await.expect("offer");
    let client = WebRtcPeer::new().await.expect("client peer");
    let raw_answer = client.accept_offer(offer).await.expect("answer");

    // Simulate a remote peer (e.g. iOS libwebrtc) whose SDP Answer strips
    // the playout-delay extmap line. Host must clear the extension ID after
    // answer negotiation so rtc's sender never rejects video RTP packets.
    let stripped_answer: String = raw_answer
        .lines()
        .filter(|line| !line.contains("playout-delay"))
        .map(|line| format!("{line}\r\n"))
        .collect();
    host.accept_answer(stripped_answer)
        .await
        .expect("accept stripped answer");

    assert!(
        host.wait_connected(Duration::from_secs(6)).await,
        "host peer must connect"
    );

    let fake_idr = vec![
        0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xe0, 0x1f, 0x00, 0x00, 0x00, 0x01, 0x68, 0xce, 0x38,
        0x80, 0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21,
    ];
    host.write_video(fake_idr, Duration::from_millis(16))
        .await
        .expect("write_video succeeds without playout-delay");
    host.close().await;
    client.close().await;
}
