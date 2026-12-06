use crate::error::ProtocolError;
use serde::{Deserialize, Serialize};

/// Session quality/profile negotiated during signaling.
///
/// Sending this over the wire lets the iPhone change bitrate/resolution
/// without restarting the stream.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionConfig {
    pub width: u32,
    pub height: u32,
    pub fps: u8,
    pub video_bitrate_kbps: u32,
    pub audio_bitrate_kbps: u32,
    /// 10 or 20 ms Opus frames.
    pub audio_frame_ms: u8,
    pub prefer_hw_encoder: bool,
    /// `None` means full display; otherwise an opaque platform window id.
    pub capture_window_id: Option<String>,
    pub monitor_index: u8,
}

impl Default for SessionConfig {
    fn default() -> Self {
        Self {
            width: 1280,
            height: 720,
            fps: 60,
            // 4.0 Mbps keeps 720p60 razor-sharp on local Wi-Fi; crank up to 12-20 Mbps on 5 GHz / USB.
            video_bitrate_kbps: 4_000,
            audio_bitrate_kbps: 128,
            audio_frame_ms: 20,
            prefer_hw_encoder: true,
            capture_window_id: None,
            monitor_index: 0,
        }
    }
}

impl SessionConfig {
    /// Ultra-low-latency profile for 2.4 GHz Wi-Fi or CPU-constrained hosts.
    pub fn software_budget() -> Self {
        Self {
            video_bitrate_kbps: 2_000,
            prefer_hw_encoder: false,
            ..Self::default()
        }
    }

    pub fn validate(&self) -> Result<(), ProtocolError> {
        if !(640..=3840).contains(&self.width) {
            return Err(ProtocolError::InvalidConfig("width must be 640..=3840".into()));
        }
        if !(360..=2160).contains(&self.height) {
            return Err(ProtocolError::InvalidConfig("height must be 360..=2160".into()));
        }
        if !(15..=120).contains(&self.fps) {
            return Err(ProtocolError::InvalidConfig("fps must be 15..=120".into()));
        }
        if !(100..=30_000).contains(&self.video_bitrate_kbps) {
            return Err(ProtocolError::InvalidConfig(
                "video bitrate must be 100..=30000 kbps".into(),
            ));
        }
        if !(32..=256).contains(&self.audio_bitrate_kbps) {
            return Err(ProtocolError::InvalidConfig(
                "audio bitrate must be 32..=256 kbps".into(),
            ));
        }
        if !matches!(self.audio_frame_ms, 10 | 20) {
            return Err(ProtocolError::InvalidConfig(
                "audio frame must be 10 or 20 ms".into(),
            ));
        }
        if self.monitor_index > 7 {
            return Err(ProtocolError::InvalidConfig(
                "monitor index must be 0..=7".into(),
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_config_is_valid() {
        assert!(SessionConfig::default().validate().is_ok());
        assert!(SessionConfig::software_budget().validate().is_ok());
    }

    #[test]
    fn rejects_out_of_range_values() {
        let bad = SessionConfig {
            fps: 0,
            ..SessionConfig::default()
        };
        assert!(matches!(bad.validate(), Err(ProtocolError::InvalidConfig(_))));
        let bad = SessionConfig {
            audio_frame_ms: 30,
            ..SessionConfig::default()
        };
        assert!(bad.validate().is_err());
    }
}
