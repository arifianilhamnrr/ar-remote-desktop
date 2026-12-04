//! WebRTC peer connection with H.264 video, Opus stereo audio, and local LAN
//! data channels (`ctrl-reliable`, `input-fast`, `telemetry`).
//!
//! Architecture contract (`docs/ARCHITECTURE.md`):
//! - Host is the **Offerer** (adds H.264 video track, Opus audio track, and 3
//!   DataChannels, binds to routable LAN UDP address(es), gathers host ICE
//!   candidates, and sends the SDP Offer).
//! - Client (iPhone) is the **Answerer** (automatically matches Host's H.264 +
//!   Opus tracks and returns SDP Answer + optional trickle ICE candidates).
//! - Negotiated RTP payload types are queried from each `RtpSender` after
//!   remote description is applied so packets are never rejected with
//!   `unsupported codec type by this transceiver`.

use crate::TransportError;
use bytes::BytesMut;
use rtc::interceptor::Registry;
use rtc::media::Sample;
use rtc::media_stream::MediaStreamTrack;
use rtc::peer_connection::configuration::interceptor_registry::register_default_interceptors;
use rtc::peer_connection::configuration::media_engine::{
    MIME_TYPE_H264, MIME_TYPE_OPUS, MediaEngine,
};
use rtc::peer_connection::transport::RTCIceCandidateInit;
use rtc::rtp_transceiver::rtp_sender::{
    RTCPFeedback, RTCRtpCodec, RTCRtpCodecParameters, RTCRtpCodingParameters,
    RTCRtpEncodingParameters, RtpCodecKind,
};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::{mpsc, Notify};
use webrtc::data_channel::{DataChannel, DataChannelEvent};
use webrtc::media_stream::track_local::static_sample::TrackLocalStaticSample;
use webrtc::media_stream::track_local::TrackLocal;
use webrtc::peer_connection::{
    PeerConnection, PeerConnectionBuilder, PeerConnectionEventHandler, RTCIceGatheringState,
    RTCPeerConnectionState, RTCSessionDescription,
};
use webrtc::rtp_transceiver::RtpSender;
use webrtc::runtime::default_runtime;

pub const CHANNELS: [&str; 3] = ["ctrl-reliable", "input-fast", "telemetry"];
const STREAM_ID: &str = "ar-stream";
const DEFAULT_H264_PT: u8 = 102;
const DEFAULT_OPUS_PT: u8 = 111;

struct PeerHandler {
    incoming: mpsc::UnboundedSender<(String, Vec<u8>)>,
    gather_complete: Arc<Notify>,
    gather_done: Arc<AtomicBool>,
    connected: Arc<AtomicBool>,
    connected_notify: Arc<Notify>,
}

#[async_trait::async_trait]
impl PeerConnectionEventHandler for PeerHandler {
    async fn on_ice_gathering_state_change(&self, state: RTCIceGatheringState) {
        tracing::info!("[webrtc] ICE gathering state: {state}");
        if state == RTCIceGatheringState::Complete {
            self.gather_done.store(true, Ordering::Release);
            self.gather_complete.notify_waiters();
        }
    }

    async fn on_connection_state_change(&self, state: RTCPeerConnectionState) {
        tracing::info!("[webrtc] connection state: {state}");
        match state {
            RTCPeerConnectionState::Connected => {
                self.connected.store(true, Ordering::Release);
                self.connected_notify.notify_waiters();
            }
            RTCPeerConnectionState::Disconnected
            | RTCPeerConnectionState::Failed
            | RTCPeerConnectionState::Closed => {
                self.connected.store(false, Ordering::Release);
            }
            _ => {}
        }
    }

    async fn on_data_channel(&self, channel: Arc<dyn DataChannel>) {
        let incoming = self.incoming.clone();
        tokio::spawn(async move {
            let label = channel.label().await.unwrap_or_default();
            while let Some(event) = channel.poll().await {
                if let DataChannelEvent::OnMessage(message) = event {
                    let _ = incoming.send((label.clone(), message.data.to_vec()));
                }
            }
        });
    }
}

/// One side of a local WebRTC session. No STUN/TURN: LAN only.
pub struct WebRtcPeer {
    peer: Arc<dyn PeerConnection>,
    channels: HashMap<String, Arc<dyn DataChannel>>,
    incoming: mpsc::UnboundedReceiver<(String, Vec<u8>)>,
    video_track: Option<Arc<TrackLocalStaticSample>>,
    video_sender: Option<Arc<dyn RtpSender>>,
    audio_track: Option<Arc<TrackLocalStaticSample>>,
    audio_sender: Option<Arc<dyn RtpSender>>,
    video_codec: RTCRtpCodecParameters,
    audio_codec: RTCRtpCodecParameters,
    video_ssrc: u32,
    audio_ssrc: u32,
    video_payload_type: AtomicU8,
    audio_payload_type: AtomicU8,
    gather_complete: Arc<Notify>,
    gather_done: Arc<AtomicBool>,
    connected: Arc<AtomicBool>,
    connected_notify: Arc<Notify>,
}

impl WebRtcPeer {
    /// Create a peer bound to `0.0.0.0:0` (used by local unit tests).
    pub async fn new() -> Result<Self, TransportError> {
        Self::new_with_udp_addrs(vec!["127.0.0.1:0".to_owned()]).await
    }

    /// Create a peer bound explicitly to routable LAN IPv4 addresses (e.g.
    /// `["192.168.0.101:0"]`) so ICE host candidates are reachable from iPhone.
    pub async fn new_with_udp_addrs(udp_addrs: Vec<String>) -> Result<Self, TransportError> {
        let (incoming_tx, incoming_rx) = mpsc::unbounded_channel();
        let gather_complete = Arc::new(Notify::new());
        let gather_done = Arc::new(AtomicBool::new(false));
        let connected = Arc::new(AtomicBool::new(false));
        let connected_notify = Arc::new(Notify::new());

        let handler = Arc::new(PeerHandler {
            incoming: incoming_tx,
            gather_complete: gather_complete.clone(),
            gather_done: gather_done.clone(),
            connected: connected.clone(),
            connected_notify: connected_notify.clone(),
        });

        let video_codec = RTCRtpCodecParameters {
            rtp_codec: RTCRtpCodec {
                mime_type: MIME_TYPE_H264.to_owned(),
                clock_rate: 90_000,
                channels: 0,
                sdp_fmtp_line:
                    "level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f"
                        .to_owned(),
                rtcp_feedback: vec![
                    RTCPFeedback {
                        typ: "nack".to_owned(),
                        parameter: String::new(),
                    },
                    RTCPFeedback {
                        typ: "nack".to_owned(),
                        parameter: "pli".to_owned(),
                    },
                    RTCPFeedback {
                        typ: "ccm".to_owned(),
                        parameter: "fir".to_owned(),
                    },
                ],
            },
            payload_type: DEFAULT_H264_PT,
            ..Default::default()
        };

        let audio_codec = RTCRtpCodecParameters {
            rtp_codec: RTCRtpCodec {
                mime_type: MIME_TYPE_OPUS.to_owned(),
                clock_rate: 48_000,
                channels: 2,
                sdp_fmtp_line: "minptime=10;useinbandfec=1;stereo=1;sprop-stereo=1".to_owned(),
                rtcp_feedback: vec![],
            },
            payload_type: DEFAULT_OPUS_PT,
            ..Default::default()
        };

        let mut media_engine = MediaEngine::default();
        media_engine
            .register_codec(video_codec.clone(), RtpCodecKind::Video)
            .map_err(|e| TransportError::Signaling(format!("H264 codec: {e}")))?;
        media_engine
            .register_codec(audio_codec.clone(), RtpCodecKind::Audio)
            .map_err(|e| TransportError::Signaling(format!("Opus codec: {e}")))?;
        let registry = register_default_interceptors(Registry::new(), &mut media_engine)
            .map_err(|e| TransportError::Signaling(format!("interceptors: {e}")))?;

        let runtime = default_runtime()
            .ok_or_else(|| TransportError::Signaling("no WebRTC runtime available".into()))?;
        let addrs: Vec<String> = if udp_addrs.is_empty() {
            vec!["0.0.0.0:0".to_owned()]
        } else {
            udp_addrs
        };
        let peer: Arc<dyn PeerConnection> = Arc::new(
            PeerConnectionBuilder::new()
                .with_media_engine(media_engine)
                .with_interceptor_registry(registry)
                .with_handler(handler)
                .with_runtime(runtime)
                .with_udp_addrs(addrs)
                .build()
                .await
                .map_err(|e| TransportError::Signaling(format!("peer connection: {e}")))?,
        );

        Ok(Self {
            peer,
            channels: HashMap::new(),
            incoming: incoming_rx,
            video_track: None,
            video_sender: None,
            audio_track: None,
            audio_sender: None,
            video_codec,
            audio_codec,
            video_ssrc: 0xA4_5C_EE01,
            audio_ssrc: 0xA4_5C_AA02,
            video_payload_type: AtomicU8::new(DEFAULT_H264_PT),
            audio_payload_type: AtomicU8::new(DEFAULT_OPUS_PT),
            gather_complete,
            gather_done,
            connected,
            connected_notify,
        })
    }

    pub fn is_connected(&self) -> bool {
        self.connected.load(Ordering::Acquire)
    }

    pub async fn wait_connected(&self, timeout: Duration) -> bool {
        if self.is_connected() {
            return true;
        }
        let _ = tokio::time::timeout(timeout, self.connected_notify.notified()).await;
        self.is_connected()
    }

    /// Host side creates the three data channels before offering.
    pub async fn create_channels(&mut self) -> Result<(), TransportError> {
        let options = Some(webrtc::data_channel::RTCDataChannelInit {
            ordered: true,
            ..Default::default()
        });
        let fast = Some(webrtc::data_channel::RTCDataChannelInit {
            ordered: false,
            max_retransmits: Some(0),
            ..Default::default()
        });
        for label in CHANNELS {
            let config = if label == "input-fast" || label == "telemetry" {
                fast.clone()
            } else {
                options.clone()
            };
            let channel = self
                .peer
                .create_data_channel(label, config)
                .await
                .map_err(|e| TransportError::Signaling(format!("data channel {label}: {e}")))?;
            self.channels.insert(label.to_owned(), channel);
        }
        Ok(())
    }

    /// Attach the H.264 video track before creating the offer.
    pub async fn add_video_track(&mut self) -> Result<(), TransportError> {
        let encoding = RTCRtpEncodingParameters {
            rtp_coding_parameters: RTCRtpCodingParameters {
                ssrc: Some(self.video_ssrc),
                ..Default::default()
            },
            codec: self.video_codec.rtp_codec.clone(),
            ..Default::default()
        };
        let track = Arc::new(
            TrackLocalStaticSample::new(
                Instant::now(),
                MediaStreamTrack::new(
                    STREAM_ID.to_owned(),
                    "ar-video".to_owned(),
                    "ar-video".to_owned(),
                    RtpCodecKind::Video,
                    vec![encoding],
                ),
            )
            .map_err(|e| TransportError::Signaling(format!("video track: {e}")))?,
        );
        let sender = self
            .peer
            .add_track(track.clone() as Arc<dyn TrackLocal>)
            .await
            .map_err(|e| TransportError::Signaling(format!("add video track: {e}")))?;
        self.video_track = Some(track);
        self.video_sender = Some(sender);
        Ok(())
    }

    /// Attach the Opus 48 kHz stereo audio track (same stream ID for A/V sync).
    pub async fn add_audio_track(&mut self) -> Result<(), TransportError> {
        let encoding = RTCRtpEncodingParameters {
            rtp_coding_parameters: RTCRtpCodingParameters {
                ssrc: Some(self.audio_ssrc),
                ..Default::default()
            },
            codec: self.audio_codec.rtp_codec.clone(),
            ..Default::default()
        };
        let track = Arc::new(
            TrackLocalStaticSample::new(
                Instant::now(),
                MediaStreamTrack::new(
                    STREAM_ID.to_owned(),
                    "ar-audio".to_owned(),
                    "ar-audio".to_owned(),
                    RtpCodecKind::Audio,
                    vec![encoding],
                ),
            )
            .map_err(|e| TransportError::Signaling(format!("audio track: {e}")))?,
        );
        let sender = self
            .peer
            .add_track(track.clone() as Arc<dyn TrackLocal>)
            .await
            .map_err(|e| TransportError::Signaling(format!("add audio track: {e}")))?;
        self.audio_track = Some(track);
        self.audio_sender = Some(sender);
        Ok(())
    }

    /// Resolve the actual negotiated payload types from the RTP senders after
    /// remote description has been set.
    async fn refresh_negotiated_payload_types(&self) {
        if let Some(sender) = &self.video_sender {
            if let Ok(params) = sender.get_parameters().await {
                if let Some(codec) = params.rtp_parameters.codecs.first() {
                    self.video_payload_type
                        .store(codec.payload_type, Ordering::Release);
                    tracing::info!(
                        "[webrtc] negotiated video codec: {} PT={}",
                        codec.rtp_codec.mime_type,
                        codec.payload_type
                    );
                }
            }
        }
        if let Some(sender) = &self.audio_sender {
            if let Ok(params) = sender.get_parameters().await {
                if let Some(codec) = params.rtp_parameters.codecs.first() {
                    self.audio_payload_type
                        .store(codec.payload_type, Ordering::Release);
                    tracing::info!(
                        "[webrtc] negotiated audio codec: {} PT={}",
                        codec.rtp_codec.mime_type,
                        codec.payload_type
                    );
                }
            }
        }
    }

    /// Push one already-encoded Annex-B H.264 access unit to the video track.
    pub async fn write_video(
        &self,
        data: Vec<u8>,
        duration: Duration,
    ) -> Result<(), TransportError> {
        let track = self
            .video_track
            .as_ref()
            .ok_or_else(|| TransportError::Signaling("video track not attached".into()))?;
        let pt = self.video_payload_type.load(Ordering::Acquire);
        track
            .sample_writer(self.video_ssrc, pt)
            .write_sample(&Sample {
                data: BytesMut::from(data.as_slice()).freeze(),
                duration,
                ..Sample::new(Instant::now())
            })
            .await
            .map_err(|e| TransportError::Signaling(format!("write video sample (PT={pt}): {e}")))
    }

    /// Push one 20 ms Opus packet to the audio track.
    pub async fn write_audio(
        &self,
        data: Vec<u8>,
        duration: Duration,
    ) -> Result<(), TransportError> {
        let track = self
            .audio_track
            .as_ref()
            .ok_or_else(|| TransportError::Signaling("audio track not attached".into()))?;
        let pt = self.audio_payload_type.load(Ordering::Acquire);
        track
            .sample_writer(self.audio_ssrc, pt)
            .write_sample(&Sample {
                data: BytesMut::from(data.as_slice()).freeze(),
                duration,
                ..Sample::new(Instant::now())
            })
            .await
            .map_err(|e| TransportError::Signaling(format!("write audio sample (PT={pt}): {e}")))
    }

    pub async fn create_offer(&self) -> Result<String, TransportError> {
        let offer = self
            .peer
            .create_offer(None)
            .await
            .map_err(|e| TransportError::Signaling(format!("create offer: {e}")))?;
        self.peer
            .set_local_description(offer)
            .await
            .map_err(|e| TransportError::Signaling(format!("local offer: {e}")))?;
        Ok(self.gathered_sdp().await)
    }

    pub async fn accept_offer(&self, sdp: String) -> Result<String, TransportError> {
        let offer = RTCSessionDescription::offer(sdp)
            .map_err(|e| TransportError::Signaling(format!("parse offer: {e}")))?;
        self.peer
            .set_remote_description(offer)
            .await
            .map_err(|e| TransportError::Signaling(format!("remote offer: {e}")))?;
        let answer = self
            .peer
            .create_answer(None)
            .await
            .map_err(|e| TransportError::Signaling(format!("create answer: {e}")))?;
        self.peer
            .set_local_description(answer)
            .await
            .map_err(|e| TransportError::Signaling(format!("local answer: {e}")))?;
        self.refresh_negotiated_payload_types().await;
        Ok(self.gathered_sdp().await)
    }

    /// Wait for ICE gathering to finish (or until candidates appear) so a single
    /// SDP carries all local LAN host candidates.
    async fn gathered_sdp(&self) -> String {
        if !self.gather_done.load(Ordering::Acquire) {
            let _ = tokio::time::timeout(
                Duration::from_secs(3),
                self.gather_complete.notified(),
            )
            .await;
        }
        // Fallback poll in case gathering finished slightly before local_description updated.
        for _ in 0..20 {
            if let Some(description) = self.peer.local_description().await {
                if description.sdp.contains("a=candidate") {
                    return description.sdp;
                }
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        self.peer
            .local_description()
            .await
            .map(|description| description.sdp)
            .unwrap_or_default()
    }

    pub async fn accept_answer(&self, sdp: String) -> Result<(), TransportError> {
        let answer = RTCSessionDescription::answer(sdp)
            .map_err(|e| TransportError::Signaling(format!("parse answer: {e}")))?;
        self.peer
            .set_remote_description(answer)
            .await
            .map_err(|e| TransportError::Signaling(format!("remote answer: {e}")))?;
        self.refresh_negotiated_payload_types().await;
        Ok(())
    }

    pub async fn add_ice_candidate(
        &self,
        candidate: String,
        sdp_mid: Option<String>,
        sdp_mline_index: Option<u16>,
    ) -> Result<(), TransportError> {
        if candidate.is_empty() {
            return Ok(());
        }
        self.peer
            .add_ice_candidate(RTCIceCandidateInit {
                candidate,
                sdp_mid,
                sdp_mline_index,
                username_fragment: None,
                url: None,
            })
            .await
            .map_err(|e| TransportError::Signaling(format!("add ice candidate: {e}")))
    }

    pub async fn send(&self, label: &str, data: Vec<u8>) -> Result<(), TransportError> {
        let channel = self
            .channels
            .get(label)
            .ok_or_else(|| TransportError::Signaling(format!("no data channel: {label}")))?;
        channel
            .send(BytesMut::from(data.as_slice()))
            .await
            .map_err(|e| TransportError::Signaling(format!("send {label}: {e}")))
    }

    pub async fn recv(&mut self, timeout: Duration) -> Option<(String, Vec<u8>)> {
        tokio::time::timeout(timeout, self.incoming.recv())
            .await
            .ok()
            .flatten()
    }

    pub async fn close(&self) {
        self.connected.store(false, Ordering::Release);
        let _ = self.peer.close().await;
    }
}
