//! Pure-Rust RFC 6716 Opus stereo encoder (BSD-3-Clause via `opus1`).
//!
//! Uses **10 ms** frames (`480 samples/ch`) with a tight 20 ms max FIFO backlog
//! so audio never drags video A/V sync behind on WebRTC.

use crate::{CodecError, EncodedAudio};
use ar_capture::AudioChunk;
use opus1::{Application, Bitrate, Channels, OpusEncoder, SampleRate};
use std::collections::VecDeque;
use std::num::NonZeroU32;

/// 10 ms @ 48 kHz = 480 samples per channel (960 interleaved f32 values).
pub const OPUS_FRAME_SAMPLES_PER_CH: usize = 480;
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
            Application::RestrictedLowDelay,
        )
        .map_err(|e| CodecError::EncodingFailed(format!("opus init: {e:?}")))?;

        let bps = bitrate_kbps.clamp(32, 256).saturating_mul(1_000);
        if let Some(nz) = NonZeroU32::new(bps) {
            encoder.set_bitrate(Bitrate::BitsPerSecond(nz));
        }
        let _ = encoder.set_complexity(4);

        Ok(Self {
            encoder,
            fifo: VecDeque::with_capacity(OPUS_FRAME_FLOATS * 4),
            out_buf: vec![0u8; 4000],
        })
    }

    /// Feed a captured PCM chunk and drain zero or more 10 ms Opus packets.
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

        // Strict low-latency cap: drop stale audio beyond 30 ms.
        let max_backlog = OPUS_FRAME_FLOATS * 3;
        if self.fifo.len() > max_backlog {
            let drop_count = (self.fifo.len() - OPUS_FRAME_FLOATS) & !1;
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
                frame_ms: 10,
            });
            pts_us = pts_us.saturating_add(10_000);
        }

        Ok(packets)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_48khz_stereo_pcm_into_10ms_opus_packets() {
        let mut enc = OpusAudioEncoder::new(96).expect("opus encoder");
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
        let first = enc.push_and_encode(&chunk).expect("encode 1");
        assert_eq!(first.len(), 2);
        assert_eq!(first[0].frame_ms, 10);
        assert!(!first[0].data.is_empty());
    }
}
