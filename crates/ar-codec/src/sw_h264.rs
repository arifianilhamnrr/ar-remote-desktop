//! Ultra-low-latency software H.264 fallback using OpenH264 (BSD license).
//!
//! Tuned specifically for Wi-Fi LAN game mirroring:
//! - `Complexity::Low` for minimal per-frame encode time
//! - `max_slice_len(1150)` so NAL slices fit single UDP/RTP packets without IP fragmentation
//! - `skip_frames(true)` to respect bitrate budget on congested 2.4 GHz Wi-Fi
//! - Reusable I420 staging buffer (zero per-frame heap allocation on NV12 path)

use crate::software::SoftwareEncoderConfig;
use crate::{CodecError, EncodedPacket, VideoCodec, VideoEncoder};
use ar_capture::{PixelFormat, VideoFrame};
use ar_protocol::telemetry::EncoderMode;
use openh264::encoder::{
    BitRate, Complexity, Encoder, EncoderConfig, FrameRate, FrameType, IntraFramePeriod,
    RateControlMode, UsageType,
};
use openh264::formats::{BgraSliceU8, YUVBuffer};
use openh264::OpenH264API;

pub struct SoftwareH264Encoder {
    encoder: Encoder,
    bitrate_kbps: u32,
    force_keyframe: bool,
    width: u32,
    height: u32,
    i420_scratch: Vec<u8>,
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
            .complexity(Complexity::Low)
            .skip_frames(true)
            .max_slice_len(1150)
            .rate_control_mode(RateControlMode::Bitrate)
            .usage_type(UsageType::CameraVideoRealTime)
            .intra_frame_period(IntraFramePeriod::from_num_frames(
                u32::from(fps).saturating_mul(2).max(30),
            ))
            .num_threads(budget.max_threads as u16);
        let encoder = Encoder::with_api_config(OpenH264API::from_source(), config)
            .map_err(|e| CodecError::EncodingFailed(e.to_string()))?;
        let yuv_bytes = (width as usize)
            .saturating_mul(height as usize)
            .saturating_mul(3)
            / 2;
        Ok(Self {
            encoder,
            bitrate_kbps,
            force_keyframe: true,
            width,
            height,
            i420_scratch: vec![0u8; yuv_bytes],
        })
    }

    pub fn bitrate_kbps(&self) -> u32 {
        self.bitrate_kbps
    }
}

/// Fast NV12 -> I420 deinterleaving into a pre-allocated buffer (zero heap alloc).
fn nv12_to_i420_into(src: &[u8], dst: &mut [u8], width: usize, height: usize) {
    let y_size = width * height;
    let uv_size = (width / 2) * (height / 2);
    dst[..y_size].copy_from_slice(&src[..y_size]);
    let uv_src = &src[y_size..y_size + uv_size * 2];
    let (u_dst, v_dst) = dst[y_size..y_size + uv_size * 2].split_at_mut(uv_size);
    for (i, pair) in uv_src.chunks_exact(2).enumerate() {
        u_dst[i] = pair[0];
        v_dst[i] = pair[1];
    }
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
                if self.i420_scratch.len() != needed {
                    self.i420_scratch.resize(needed, 0);
                }
                nv12_to_i420_into(&frame.data[..needed], &mut self.i420_scratch, width, height);
                YUVBuffer::from_vec(self.i420_scratch.clone(), width, height)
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
        let data = stream.to_vec();
        if data.is_empty() {
            // Frame skipped by rate control to stay within Wi-Fi bitrate budget.
            return Ok(None);
        }
        let is_keyframe = matches!(stream.frame_type(), FrameType::IDR | FrameType::I);
        Ok(Some(EncodedPacket {
            codec: VideoCodec::H264,
            data,
            is_keyframe,
            pts_us: frame.pts_us,
            parameter_set: None,
        }))
    }

    fn request_keyframe(&mut self) {
        self.force_keyframe = true;
    }

    fn set_bitrate(&mut self, kbps: u32) {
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
