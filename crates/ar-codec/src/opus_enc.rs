//! Pure-Rust RFC 6716 Opus stereo encoder (BSD-3-Clause via `opus1`).
//!
//! Uses standard **20 ms** WebRTC frames (`960 samples/ch`) so macOS CoreAudio's
//! 1024-sample (~21.3 ms) chunks map smoothly 1:1 without packet bursts or
//! premature FIFO drops.

use crate::{CodecError, EncodedAudio};
use ar_capture::AudioChunk;
use opus1::{Application, Bitrate, Channels, OpusEncoder, SampleRate};
use std::collections::VecDeque;
use std::num::NonZeroU32;

/// 20 ms @ 48 kHz = 960 samples per channel (1920 interleaved f32 values).
pub const OPUS_FRAME_SAMPLES_PER_CH: usize = 960;
pub const OPUS_CHANNELS: usize = 2;
pub const OPUS_FRAME_FLOATS: usize = OPUS_FRAME_SAMPLES_PER_CH * OPUS_CHANNELS;

pub struct OpusAudioEncoder {
    encoder: OpusEncoder,
    fifo: VecDeque<f32>,
    out_buf: Vec<u8>,
}

impl OpusAudioEncoder {
    pub fn new(bitrate_kbps: u32) -> Result<Self, CodecError> {
        let mut encoder = OpusEncoder::new(
            SampleRate::Hz48000,
            Channels::Stereo,
            Application::Audio,
        )
        .map_err(|e| CodecError::EncodingFailed(format!("opus init: {e:?}")))?;

        let bps = bitrate_kbps.clamp(64, 256).saturating_mul(1_000);
        if let Some(nz) = NonZeroU32::new(bps) {
            encoder.set_bitrate(Bitrate::BitsPerSecond(nz));
        }
        let _ = encoder.set_complexity(5);
        encoder.set_vbr(true);
        encoder.set_vbr_constraint(true);
        let _ = encoder.set_packet_loss_perc(5);

        Ok(Self {
            encoder,
            fifo: VecDeque::with_capacity(OPUS_FRAME_FLOATS * 8),
            out_buf: vec![0u8; 4000],
        })
    }

    /// Clear any stale PCM samples when a client disconnects or audio is muted.
    pub fn clear_buffer(&mut self) {
        self.fifo.clear();
    }

    /// Feed a captured PCM chunk and drain zero or more smoothly-sized 20 ms Opus packets.
    pub fn push_and_encode(&mut self, chunk: &AudioChunk) -> Result<Vec<EncodedAudio>, CodecError> {
        if chunk.channels == 1 {
            for &s in &chunk.samples {
                let clamped = s.clamp(-1.0, 1.0);
                self.fifo.push_back(clamped);
                self.fifo.push_back(clamped);
            }
        } else {
            for &s in &chunk.samples {
                self.fifo.push_back(s.clamp(-1.0, 1.0));
            }
        }

        // Generous 120 ms ceiling: never trims normal 1024/2048-sample CoreAudio
        // chunks, only protects against multi-hundred-ms stall backlog.
        let max_backlog = OPUS_FRAME_FLOATS * 6;
        if self.fifo.len() > max_backlog {
            let drop_count = (self.fifo.len() - OPUS_FRAME_FLOATS * 2) & !1;
            self.fifo.drain(..drop_count);
        }

        let mut packets = Vec::new();
        let mut frame = [0.0f32; OPUS_FRAME_FLOATS];
        let mut pts_us = chunk.pts_us;

        while self.fifo.len() >= OPUS_FRAME_FLOATS {
            for slot in &mut frame {
                if let Some(sample) = self.fifo.pop_front() {
                    *slot = sample;
                }
            }
            let written = self
                .encoder
                .encode(&frame, OPUS_FRAME_SAMPLES_PER_CH, &mut self.out_buf)
                .map_err(|e| CodecError::EncodingFailed(format!("opus encode: {e:?}")))?;
            packets.push(EncodedAudio {
                data: self.out_buf[..written].to_vec(),
                pts_us,
                frame_ms: 20,
            });
            pts_us = pts_us.saturating_add(20_000);
        }

        Ok(packets)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_48khz_stereo_pcm_into_smooth_20ms_opus_packets_without_drops() {
        let mut enc = OpusAudioEncoder::new(128).expect("opus encoder");
        let mut samples = Vec::with_capacity(1024 * 2);
        for i in 0..1024 {
            let v = ((i as f32) * 440.0 * std::f32::consts::TAU / 48_000.0).sin() * 0.2;
            samples.push(v);
            samples.push(v);
        }
        let chunk = AudioChunk {
            sample_rate_hz: 48_000,
            channels: 2,
            samples,
            pts_us: 1000,
        };
        // Feed 20 consecutive 1024-sample CoreAudio chunks (20480 samples -> 21.33 x 960 = 21 packets)
        let mut total_packets = 0usize;
        for _ in 0..20 {
            let pkts = enc.push_and_encode(&chunk).expect("encode");
            for p in &pkts {
                assert_eq!(p.frame_ms, 20);
                assert!(!p.data.is_empty());
            }
            total_packets += pkts.len();
        }
        assert_eq!(total_packets, 21, "no samples may be silently dropped from FIFO");
    }
}
