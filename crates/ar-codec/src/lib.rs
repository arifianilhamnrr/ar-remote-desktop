//! Encoder contracts and fallback policy.
//!
//! Hardware backends (VideoToolbox / VA-API / NVENC) are selected by
//! [`probe::EncoderProbe`]. If the 1-frame probe fails or exceeds its latency
//! budget, the thread-capped software profile in [`software`] is used.

pub mod opus_enc;
pub mod probe;
pub mod software;
pub mod sw_h264;

pub use opus_enc::OpusAudioEncoder;
pub use sw_h264::SoftwareH264Encoder;

#[cfg(target_os = "macos")]
pub mod videotoolbox;
#[cfg(target_os = "macos")]
pub use videotoolbox::{probe_hardware_encoder, probe_with_timing, VideoToolboxEncoder};

use ar_capture::{AudioChunk, VideoFrame};
use ar_protocol::telemetry::EncoderMode;
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VideoCodec {
    H264,
    Hevc,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EncodedPacket {
    pub codec: VideoCodec,
    pub data: Vec<u8>,
    pub is_keyframe: bool,
    pub pts_us: i64,
    /// SPS/PPS, when the backend emits them out of band.
    pub parameter_set: Option<Vec<u8>>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct EncodedAudio {
    pub data: Vec<u8>,
    pub pts_us: i64,
    pub frame_ms: u8,
}

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum CodecError {
    #[error("hardware encoder unavailable: {0}")]
    HardwareUnavailable(String),
    #[error("encoder not initialized")]
    NotInitialized,
    #[error("invalid frame: {0}")]
    InvalidFrame(String),
    #[error("encoding failed: {0}")]
    EncodingFailed(String),
}

pub trait VideoEncoder {
    fn encode(&mut self, frame: VideoFrame) -> Result<Option<EncodedPacket>, CodecError>;
    /// Force the next frame to be a keyframe (PLI / keyframe request).
    fn request_keyframe(&mut self);
    fn set_bitrate(&mut self, kbps: u32);
    fn mode(&self) -> EncoderMode;
}

pub trait AudioEncoder {
    fn encode(&mut self, chunk: AudioChunk) -> Result<EncodedAudio, CodecError>;
}

/// Backend-independent encoder used for loopback tests and the local
/// self-check screen. It never pretends to be hardware accelerated.
#[derive(Debug)]
pub struct LoopbackVideoEncoder {
    mode: EncoderMode,
    bitrate_kbps: u32,
    force_keyframe: bool,
}

impl LoopbackVideoEncoder {
    pub fn new(mode: EncoderMode, bitrate_kbps: u32) -> Self {
        Self {
            mode,
            bitrate_kbps,
            force_keyframe: true,
        }
    }

    pub fn bitrate_kbps(&self) -> u32 {
        self.bitrate_kbps
    }
}

impl VideoEncoder for LoopbackVideoEncoder {
    fn encode(&mut self, frame: VideoFrame) -> Result<Option<EncodedPacket>, CodecError> {
        if frame.is_empty() {
            return Err(CodecError::InvalidFrame("empty frame".into()));
        }
        let packet = EncodedPacket {
            codec: VideoCodec::H264,
            data: frame.data,
            is_keyframe: self.force_keyframe,
            pts_us: frame.pts_us,
            parameter_set: None,
        };
        self.force_keyframe = false;
        Ok(Some(packet))
    }

    fn request_keyframe(&mut self) {
        self.force_keyframe = true;
    }

    fn set_bitrate(&mut self, kbps: u32) {
        self.bitrate_kbps = kbps;
    }

    fn mode(&self) -> EncoderMode {
        self.mode
    }
}

#[derive(Debug, Default)]
pub struct LoopbackAudioEncoder;

impl AudioEncoder for LoopbackAudioEncoder {
    fn encode(&mut self, chunk: AudioChunk) -> Result<EncodedAudio, CodecError> {
        let bytes: Vec<u8> = chunk
            .samples
            .iter()
            .flat_map(|sample| sample.to_le_bytes())
            .collect();
        let frame_ms = if chunk.sample_rate_hz == 0 {
            20
        } else {
            ((chunk.samples.len() as u32 / chunk.channels as u32 * 1000)
                / chunk.sample_rate_hz) as u8
        };
        Ok(EncodedAudio {
            data: bytes,
            pts_us: chunk.pts_us,
            frame_ms,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ar_capture::PixelFormat;

    fn frame(pts_us: i64) -> VideoFrame {
        VideoFrame {
            width: 1280,
            height: 720,
            format: PixelFormat::Nv12,
            data: vec![7; 64],
            pts_us,
        }
    }

    #[test]
    fn loopback_encoder_emits_first_keyframe_only() {
        let mut encoder = LoopbackVideoEncoder::new(EncoderMode::SoftwareFast, 4_500);
        assert!(encoder.encode(frame(0)).unwrap().unwrap().is_keyframe);
        assert!(!encoder.encode(frame(33)).unwrap().unwrap().is_keyframe);
        encoder.request_keyframe();
        assert!(encoder.encode(frame(66)).unwrap().unwrap().is_keyframe);
    }

    #[test]
    fn set_bitrate_is_observable() {
        let mut encoder = LoopbackVideoEncoder::new(EncoderMode::SoftwareFast, 1);
        encoder.set_bitrate(6_000);
        assert_eq!(encoder.bitrate_kbps(), 6_000);
    }

    #[test]
    fn audio_encoder_reports_frame_duration() {
        let mut encoder = LoopbackAudioEncoder;
        let encoded = encoder
            .encode(AudioChunk {
                sample_rate_hz: 48_000,
                channels: 2,
                samples: vec![0.0; 960 * 2],
                pts_us: 0,
            })
            .unwrap();
        assert_eq!(encoded.frame_ms, 20);
        assert_eq!(encoded.data.len(), 960 * 2 * 4);
    }
}
