use serde::{Deserialize, Serialize};
use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EncoderMode {
    VideoToolboxHw,
    VaApiHw,
    NvencHw,
    /// x264 / OpenH264 `ultrafast` + `zerolatency`, thread-capped.
    SoftwareFast,
    Unknown,
}

impl EncoderMode {
    pub fn badge(&self) -> &'static str {
        match self {
            EncoderMode::VideoToolboxHw => "ENC: VT-HW",
            EncoderMode::VaApiHw => "ENC: VAAPI-HW",
            EncoderMode::NvencHw => "ENC: NVENC-HW",
            EncoderMode::SoftwareFast => "ENC: SW-FAST",
            EncoderMode::Unknown => "ENC: ?",
        }
    }

    pub fn is_hardware(&self) -> bool {
        matches!(
            self,
            EncoderMode::VideoToolboxHw | EncoderMode::VaApiHw | EncoderMode::NvencHw
        )
    }
}

impl fmt::Display for EncoderMode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.badge())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Telemetry {
    pub timestamp_ms: u64,
    pub capture_fps: f32,
    pub encode_fps: f32,
    pub encode_time_ms: f32,
    pub bitrate_kbps: u32,
    pub cpu_percent: f32,
    pub rtt_ms: u16,
    pub dropped_frames: u64,
    pub encoder_mode: EncoderMode,
}

impl Default for Telemetry {
    fn default() -> Self {
        Self {
            timestamp_ms: 0,
            capture_fps: 0.0,
            encode_fps: 0.0,
            encode_time_ms: 0.0,
            bitrate_kbps: 0,
            cpu_percent: 0.0,
            rtt_ms: 0,
            dropped_frames: 0,
            encoder_mode: EncoderMode::Unknown,
        }
    }
}
