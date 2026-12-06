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
use rtc::rtp::codec::h264::H264Payloader;
use rtc::rtp::extension::playout_delay_extension::PlayoutDelayExtension;
use rtc::rtp::packetizer::Payloader;
use rtc::shared::marshal::{Marshal, MarshalSize};
use rtc::rtp_transceiver::rtp_sender::{
    RTCPFeedback, RTCRtpCodec, RTCRtpCodecParameters, RTCRtpCodingParameters,
    RTCRtpEncodingParameters, RTCRtpHeaderExtensionCapability, RtpCodecKind,
};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU16, AtomicU8, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::{mpsc, Mutex, Notify};
use webrtc::data_channel::{DataChannel, DataChannelEvent};
use webrtc::media_stream::track_local::static_rtp::TrackLocalStaticRTP;
use webrtc::media_stream::track_local::static_sample::TrackLocalStaticSample;
use webrtc::media_stream::track_local::TrackLocal;
use webrtc::peer_connection::{
    PeerConnection, PeerConnectionBuilder, PeerConnectionEventHandler, RTCIceGatheringState,
    RTCPeerConnectionState, RTCSessionDescription,
};
use webrtc::rtp_transceiver::RtpSender;
use webrtc::runtime::default_runtime;

pub const CHANNELS: [&str; 3] = ["ctrl-reliable", "input-fast", "telemetry"];
/// Keep video and audio in distinct MediaStream IDs so libwebrtc's A/V
/// lip-sync synchronizer never delays video frames to wait for audio's NetEQ
/// jitter buffer.
const VIDEO_STREAM_ID: &str = "ar-video-stream";
const AUDIO_STREAM_ID: &str = "ar-audio-stream";
const PLAYOUT_DELAY_URI: &str = "http://www.webrtc.org/experiments/rtp-hdrext/playout-delay";
const RTP_VIDEO_MTU: usize = 1180;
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
    incoming_tx: mpsc::UnboundedSender<(String, Vec<u8>)>,
    incoming: Mutex<Option<mpsc::UnboundedReceiver<(String, Vec<u8>)>>>,
    video_track: Option<Arc<TrackLocalStaticRTP>>,
    video_sender: Option<Arc<dyn RtpSender>>,
    video_payloader: Mutex<H264Payloader>,
    video_seq: AtomicU16,
    video_start: Instant,
    video_ts_base: u32,
    audio_track: Option<Arc<TrackLocalStaticSample>>,
    audio_sender: Option<Arc<dyn RtpSender>>,
    video_codec: RTCRtpCodecParameters,
    audio_codec: RTCRtpCodecParameters,
    video_ssrc: u32,
    audio_ssrc: u32,
    video_payload_type: AtomicU8,
    video_playout_delay_ext_id: AtomicU8,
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
            incoming: incoming_tx.clone(),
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
            .register_header_extension(
                RTCRtpHeaderExtensionCapability {
                    uri: PLAYOUT_DELAY_URI.to_owned(),
                },
                RtpCodecKind::Video,
                None,
            )
            .map_err(|e| TransportError::Signaling(format!("playout-delay ext: {e}")))?;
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
            incoming_tx,
            incoming: Mutex::new(Some(incoming_rx)),
            video_track: None,
            video_sender: None,
            video_payloader: Mutex::new(H264Payloader::default()),
            video_seq: AtomicU16::new(1),
            video_start: Instant::now(),
            video_ts_base: 0x0100_0000,
            audio_track: None,
            audio_sender: None,
            video_codec,
            audio_codec,
            video_ssrc: 0xA4_5C_EE01,
            audio_ssrc: 0xA4_5C_AA02,
            video_payload_type: AtomicU8::new(DEFAULT_H264_PT),
            video_playout_delay_ext_id: AtomicU8::new(0),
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
            // Pump inbound client->host messages (e.g. remote mouse/keyboard over
            // `input-fast` / `ctrl-reliable`) into the shared incoming receiver.
            let rx_channel = channel.clone();
            let incoming_tx = self.incoming_tx.clone();
            let label_owned = label.to_owned();
            tokio::spawn(async move {
                while let Some(event) = rx_channel.poll().await {
                    if let DataChannelEvent::OnMessage(message) = event {
                        if incoming_tx
                            .send((label_owned.clone(), message.data.to_vec()))
                            .is_err()
                        {
                            break;
                        }
                    }
                }
            });
            self.channels.insert(label.to_owned(), channel);
        }
        Ok(())
    }

    /// Attach the H.264 video track before creating the offer.
    ///
    /// Uses `TrackLocalStaticRTP` so every frame carries an exact 90 kHz
    /// wall-clock RTP timestamp (zero jitter-buffer inflation after static
    /// screen pauses) and the `playout-delay` (`0 ms..0 ms`) extension.
    pub async fn add_video_track(&mut self) -> Result<(), TransportError> {
        let encoding = RTCRtpEncodingParameters {
            rtp_coding_parameters: RTCRtpCodingParameters {
                ssrc: Some(self.video_ssrc),
                ..Default::default()
            },
            codec: self.video_codec.rtp_codec.clone(),
            ..Default::default()
        };
        let track = Arc::new(TrackLocalStaticRTP::new(MediaStreamTrack::new(
            VIDEO_STREAM_ID.to_owned(),
            "ar-video".to_owned(),
            "ar-video".to_owned(),
            RtpCodecKind::Video,
            vec![encoding],
        )));
        let sender = self
            .peer
            .add_track(track.clone() as Arc<dyn TrackLocal>)
            .await
            .map_err(|e| TransportError::Signaling(format!("add video track: {e}")))?;
        self.video_track = Some(track);
        self.video_sender = Some(sender);
        Ok(())
    }

    /// Attach the Opus 48 kHz stereo audio track on an independent stream ID so
    /// audio NetEQ buffering never holds back video frames.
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
                    AUDIO_STREAM_ID.to_owned(),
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

    /// Resolve the actual post-answer negotiated payload types and header
    /// extension IDs from the RTP senders after remote description is applied.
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
                let playout_id = params
                    .rtp_parameters
                    .header_extensions
                    .iter()
                    .find(|ext| ext.uri == PLAYOUT_DELAY_URI)
                    .and_then(|ext| u8::try_from(ext.id).ok())
                    .filter(|&id| (1..=14).contains(&id))
                    .unwrap_or(0);
                self.video_playout_delay_ext_id
                    .store(playout_id, Ordering::Release);
                tracing::info!(
                    "[webrtc] negotiated video playout-delay ext id={playout_id}"
                );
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

    /// Push one already-encoded Annex-B H.264 access unit to the video track
    /// with exact 90 kHz wall-clock RTP timestamp and `playout-delay = 0..0 ms`.
    pub async fn write_video(
        &self,
        data: Vec<u8>,
        _duration: Duration,
    ) -> Result<(), TransportError> {
        let track = self
            .video_track
            .as_ref()
            .ok_or_else(|| TransportError::Signaling("video track not attached".into()))?;
        let pt = self.video_payload_type.load(Ordering::Acquire);
        let raw = BytesMut::from(data.as_slice()).freeze();
        let payloads = {
            let mut payloader = self.video_payloader.lock().await;
            payloader
                .payload(RTP_VIDEO_MTU, &raw)
                .map_err(|e| TransportError::Signaling(format!("h264 payload: {e}")))?
        };
        if payloads.is_empty() {
            return Ok(());
        }
        let rtp_ts = self
            .video_ts_base
            .wrapping_add((self.video_start.elapsed().as_secs_f64() * 90_000.0) as u32);
        let playout_ext_id = self.video_playout_delay_ext_id.load(Ordering::Acquire);
        let playout_bytes = if playout_ext_id != 0 {
            let ext = PlayoutDelayExtension::new(0, 0);
            let mut buf = BytesMut::zeroed(ext.marshal_size());
            if ext.marshal_to(&mut buf).is_ok() {
                Some(buf.freeze())
            } else {
                None
            }
        } else {
            None
        };
        let count = payloads.len();
        for (i, payload) in payloads.into_iter().enumerate() {
            let mut pkt = rtc::rtp::Packet {
                header: rtc::rtp::header::Header {
                    version: 2,
                    padding: false,
                    extension: false,
                    marker: i == count - 1,
                    payload_type: pt,
                    sequence_number: self.video_seq.fetch_add(1, Ordering::Relaxed),
                    timestamp: rtp_ts,
                    ssrc: self.video_ssrc,
                    ..Default::default()
                },
                payload,
            };
            if let Some(ext_payload) = &playout_bytes {
                let _ = pkt.header.set_extension(playout_ext_id, ext_payload.clone());
            }
            track
                .write_rtp(pkt)
                .await
                .map_err(|e| TransportError::Signaling(format!("write video rtp (PT={pt}): {e}")))?;
        }
        Ok(())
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

    /// Take ownership of the inbound DataChannel message stream (used by the
    /// Host daemon to dispatch `input-fast` / `ctrl-reliable` remote input).
    pub async fn take_incoming(&self) -> Option<mpsc::UnboundedReceiver<(String, Vec<u8>)>> {
        self.incoming.lock().await.take()
    }

    pub async fn recv(&mut self, timeout: Duration) -> Option<(String, Vec<u8>)> {
        let mut guard = self.incoming.lock().await;
        let rx = guard.as_mut()?;
        tokio::time::timeout(timeout, rx.recv())
            .await
            .ok()
            .flatten()
    }

    pub async fn close(&self) {
        self.connected.store(false, Ordering::Release);
        let _ = self.peer.close().await;
    }
}
