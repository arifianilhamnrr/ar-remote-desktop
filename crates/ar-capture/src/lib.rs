//! Capture-side contracts. OS backends implement these traits behind
//! `#[cfg(target_os = "...")]` modules; no platform code does I/O on the
//! encoder thread.

pub mod convert;
pub mod queue;
pub mod viewport;

pub use viewport::{CropRect, SharedViewport, ViewportState, ZOOM_STEPS};

#[cfg(target_os = "macos")]
pub mod macos;
#[cfg(target_os = "macos")]
pub use macos::ScreenCaptureKitCapturer;

#[cfg(any(target_os = "linux", target_os = "windows"))]
pub mod desktop;
#[cfg(any(target_os = "linux", target_os = "windows"))]
pub use desktop::DesktopCapturer;

use serde::{Deserialize, Serialize};
use std::collections::VecDeque;
use std::time::Duration;
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PixelFormat {
    /// Native output of ScreenCaptureKit and PipeWire DMA-BUF: no BGRA->YUV
    /// conversion on the CPU.
    Nv12,
    Bgra,
    I420,
    DmaBuf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VideoFrame {
    pub width: u32,
    pub height: u32,
    pub format: PixelFormat,
    pub data: Vec<u8>,
    /// Presentation timestamp in microseconds.
    pub pts_us: i64,
}

impl VideoFrame {
    pub fn is_empty(&self) -> bool {
        self.data.is_empty()
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct AudioChunk {
    pub sample_rate_hz: u32,
    pub channels: u8,
    /// Interleaved float32 samples.
    pub samples: Vec<f32>,
    pub pts_us: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CaptureTarget {
    FullDisplay(u32),
    Window(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum CaptureError {
    #[error("capture backend unavailable on this platform: {0}")]
    Unsupported(&'static str),
    #[error("permission required: {0}")]
    PermissionDenied(String),
    #[error("capture device lost: {0}")]
    DeviceLost(String),
    #[error("invalid frame: {0}")]
    InvalidFrame(String),
    #[error("capture not initialized")]
    NotInitialized,
}

pub trait VideoCapturer {
    fn start(&mut self, target: CaptureTarget) -> Result<(), CaptureError>;
    /// Returns `None` on timeout or when the capture session has stopped.
    fn next_frame(&mut self, timeout: Duration) -> Option<VideoFrame>;
    fn stop(&mut self);
}

pub trait AudioCapturer {
    fn start(&mut self) -> Result<(), CaptureError>;
    fn next_chunk(&mut self, timeout: Duration) -> Option<AudioChunk>;
    fn stop(&mut self);
}

/// Platform-independent handle for pulling captured system audio chunks.
pub trait AudioReceiver: Send + 'static {
    fn next_chunk(&self, timeout: Duration) -> Option<AudioChunk>;
}

/// Deterministic capturer used by transport/codec tests and loopback mode.
#[derive(Debug, Default)]
pub struct MockVideoCapturer {
    target: Option<CaptureTarget>,
    frames: VecDeque<VideoFrame>,
}

impl MockVideoCapturer {
    pub fn push_frame(&mut self, frame: VideoFrame) {
        self.frames.push_back(frame);
    }

    pub fn target(&self) -> Option<&CaptureTarget> {
        self.target.as_ref()
    }
}

impl VideoCapturer for MockVideoCapturer {
    fn start(&mut self, target: CaptureTarget) -> Result<(), CaptureError> {
        self.target = Some(target);
        Ok(())
    }

    fn next_frame(&mut self, _timeout: Duration) -> Option<VideoFrame> {
        self.frames.pop_front()
    }

    fn stop(&mut self) {
        self.target = None;
        self.frames.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mock_capturer_yields_frames_in_order() {
        let mut capturer = MockVideoCapturer::default();
        capturer
            .start(CaptureTarget::FullDisplay(0))
            .expect("mock start must succeed");
        for pts in [0, 33, 66] {
            capturer.push_frame(VideoFrame {
                width: 1280,
                height: 720,
                format: PixelFormat::Nv12,
                data: vec![0; 1280 * 720 * 3 / 2],
                pts_us: pts,
            });
        }
        let frames: Vec<_> = std::iter::from_fn(|| capturer.next_frame(Duration::ZERO)).collect();
        assert_eq!(frames.len(), 3);
        assert_eq!(frames[1].pts_us, 33);
        capturer.stop();
        assert!(capturer.target().is_none());
    }
}
