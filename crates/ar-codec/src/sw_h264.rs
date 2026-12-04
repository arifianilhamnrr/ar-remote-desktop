//! Low-latency software H.264 fallback using OpenH264 (BSD license).
//!
//! Used when the VideoToolbox probe fails or exceeds its latency budget —
//! the normal case on the AMD Radeon RX Vega 8 Hackintosh.

use crate::software::SoftwareEncoderConfig;
use crate::{CodecError, EncodedPacket, VideoCodec, VideoEncoder};
use ar_capture::{PixelFormat, VideoFrame};
use ar_protocol::telemetry::EncoderMode;
use openh264::encoder::{
    BitRate, Encoder, EncoderConfig, FrameRate, FrameType, IntraFramePeriod, RateControlMode,
    UsageType,
};
use openh264::formats::{BgraSliceU8, YUVBuffer};
use openh264::OpenH264API;

pub struct SoftwareH264Encoder {
    encoder: Encoder,
    bitrate_kbps: u32,
    force_keyframe: bool,
    width: u32,
    height: u32,
}

impl SoftwareH264Encoder {
    pub fn new(
        width: u32,
        height: u32,
        fps: u8,
        bitrate_kbps: u32,
        budget: SoftwareEncoderConfig,
    ) -> Result<Self, CodecError> {
        let config = EncoderConfig::new()
            .bitrate(BitRate::from_bps(bitrate_kbps.saturating_mul(1000)))
            .max_frame_rate(FrameRate::from_hz(f64::from(fps) as f32))
            .skip_frames(false)
            .rate_control_mode(RateControlMode::Bitrate)
            .usage_type(UsageType::CameraVideoRealTime)
            .intra_frame_period(IntraFramePeriod::from_num_frames(u32::from(fps).saturating_mul(2).max(30)))
            .num_threads(budget.max_threads as u16);
        let encoder = Encoder::with_api_config(OpenH264API::from_source(), config)
            .map_err(|e| CodecError::EncodingFailed(e.to_string()))?;
        Ok(Self {
            encoder,
            bitrate_kbps,
            force_keyframe: true,
            width,
            height,
        })
    }

    pub fn bitrate_kbps(&self) -> u32 {
        self.bitrate_kbps
    }
}

/// NV12 (Y plane + interleaved UV plane) -> I420 (Y + U + V planes).
fn nv12_to_i420(data: &[u8], width: usize, height: usize) -> Vec<u8> {
    let y_size = width * height;
    let uv_size = (width / 2) * (height / 2);
    let mut out = Vec::with_capacity(y_size + uv_size * 2);
    out.extend_from_slice(&data[..y_size.min(data.len())]);
    let uv = data.get(y_size..).unwrap_or_default();
    for pair in uv.chunks_exact(2).take(uv_size) {
        out.push(pair[0]);
    }
    for pair in uv.chunks_exact(2).take(uv_size) {
        out.push(pair[1]);
    }
    out
}

impl VideoEncoder for SoftwareH264Encoder {
    fn encode(&mut self, frame: VideoFrame) -> Result<Option<EncodedPacket>, CodecError> {
        if frame.width != self.width || frame.height != self.height {
            return Err(CodecError::InvalidFrame(format!(
                "expected {}x{}, got {}x{}",
                self.width, self.height, frame.width, frame.height
            )));
        }
        let (width, height) = (frame.width as usize, frame.height as usize);
        let yuv = match frame.format {
            PixelFormat::Bgra => {
                let needed = width.saturating_mul(height).saturating_mul(4);
                if frame.data.len() < needed {
                    return Err(CodecError::InvalidFrame(format!(
                        "BGRA buffer too small: {} < {needed}",
                        frame.data.len()
                    )));
                }
                let bgra = BgraSliceU8::new(&frame.data[..needed], (width, height));
                YUVBuffer::from_bgra8_source(bgra)
            }
            PixelFormat::Nv12 => {
                let needed = width.saturating_mul(height).saturating_mul(3) / 2;
                if frame.data.len() < needed {
                    return Err(CodecError::InvalidFrame(format!(
                        "NV12 buffer too small: {} < {needed}",
                        frame.data.len()
                    )));
                }
                YUVBuffer::from_vec(nv12_to_i420(&frame.data[..needed], width, height), width, height)
            }
            other => {
                return Err(CodecError::InvalidFrame(format!(
                    "unsupported pixel format for software encoder: {other:?}"
                )))
            }
        };

        if self.force_keyframe {
            self.encoder.force_intra_frame();
            self.force_keyframe = false;
        }
        let stream = self
            .encoder
            .encode(&yuv)
            .map_err(|e| CodecError::EncodingFailed(e.to_string()))?;
        let is_keyframe = matches!(stream.frame_type(), FrameType::IDR | FrameType::I);
        Ok(Some(EncodedPacket {
            codec: VideoCodec::H264,
            data: stream.to_vec(),
            is_keyframe,
            pts_us: frame.pts_us,
            parameter_set: None,
        }))
    }

    fn request_keyframe(&mut self) {
        self.force_keyframe = true;
    }

    fn set_bitrate(&mut self, kbps: u32) {
        // OpenH264 bitrate is fixed at session creation; dynamic updates are
        // applied by recreating the encoder in the host pipeline.
        self.bitrate_kbps = kbps;
    }

    fn mode(&self) -> EncoderMode {
        EncoderMode::SoftwareFast
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bgra_frame(width: u32, height: u32) -> VideoFrame {
        VideoFrame {
            width,
            height,
            format: PixelFormat::Bgra,
            data: vec![80; (width * height * 4) as usize],
            pts_us: 0,
        }
    }

    #[test]
    fn encodes_a_real_h264_keyframe() {
        let mut encoder =
            SoftwareH264Encoder::new(320, 240, 30, 1500, SoftwareEncoderConfig::from_cpu_budget(8))
                .expect("openh264 encoder");
        let packet = encoder
            .encode(bgra_frame(320, 240))
            .expect("encode")
            .expect("packet");
        assert_eq!(packet.codec, VideoCodec::H264);
        assert!(packet.is_keyframe);
        assert!(packet.data.len() > 20);
        assert_eq!(encoder.mode(), EncoderMode::SoftwareFast);
    }

    #[test]
    fn rejects_wrong_resolution() {
        let mut encoder =
            SoftwareH264Encoder::new(320, 240, 30, 1500, SoftwareEncoderConfig::from_cpu_budget(8))
                .expect("openh264 encoder");
        assert!(encoder.encode(bgra_frame(640, 480)).is_err());
    }
}
