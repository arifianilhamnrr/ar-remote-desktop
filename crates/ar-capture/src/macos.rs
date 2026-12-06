//! macOS ScreenCaptureKit backend (F-01).
//!
//! Video is delivered as NV12 pixel buffers (with BGRA fallback) and audio as
//! 48 kHz interleaved stereo Float32 PCM straight from `SCStream`; both are
//! handed off through bounded drop-oldest queues.

use crate::queue::BoundedQueue;
use crate::viewport::{CropRect, SharedViewport};
use crate::{
    AudioCapturer, AudioChunk, CaptureError, CaptureTarget, PixelFormat, VideoCapturer, VideoFrame,
};
use block2::RcBlock;
use dispatch2::{DispatchQueue, DispatchRetained};
use objc2::rc::Retained;
use objc2::runtime::NSObject;
use objc2::{define_class, AnyThread, DefinedClass};
use objc2_core_foundation::{CGPoint, CGRect, CGSize};
use objc2_core_media::{CMFormatDescription, CMSampleBuffer, CMTime};
use objc2_core_video::{
    CVPixelBuffer, CVPixelBufferGetBaseAddress, CVPixelBufferGetBaseAddressOfPlane,
    CVPixelBufferGetBytesPerRow, CVPixelBufferGetBytesPerRowOfPlane, CVPixelBufferGetHeight,
    CVPixelBufferGetHeightOfPlane, CVPixelBufferGetPixelFormatType, CVPixelBufferGetPlaneCount,
    CVPixelBufferGetWidth, CVPixelBufferLockBaseAddress, CVPixelBufferLockFlags,
    CVPixelBufferUnlockBaseAddress,
};
use objc2_foundation::{NSArray, NSError, NSObjectProtocol};
use objc2_screen_capture_kit::{
    SCContentFilter, SCDisplay, SCShareableContent, SCStream, SCStreamConfiguration,
    SCStreamOutput, SCStreamOutputType,
};
use std::cell::Cell;
use std::collections::HashMap;
use std::ffi::c_void;
use std::ptr::NonNull;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const AUDIO_FORMAT_FLAG_IS_NON_INTERLEAVED: u32 = 1 << 5;

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct AudioStreamBasicDescription {
    sample_rate: f64,
    format_id: u32,
    format_flags: u32,
    bytes_per_packet: u32,
    frames_per_packet: u32,
    bytes_per_frame: u32,
    channels_per_frame: u32,
    bits_per_channel: u32,
    reserved: u32,
}

extern "C" {
    fn CMAudioFormatDescriptionGetStreamBasicDescription(
        desc: &CMFormatDescription,
    ) -> *const AudioStreamBasicDescription;
}

static NEXT_SINK: AtomicU64 = AtomicU64::new(1);
static SINKS: OnceLock<Mutex<HashMap<u64, Arc<CaptureChannels>>>> = OnceLock::new();

fn sinks() -> &'static Mutex<HashMap<u64, Arc<CaptureChannels>>> {
    SINKS.get_or_init(|| Mutex::new(HashMap::new()))
}

struct CaptureChannels {
    video: Mutex<BoundedQueue<VideoFrame>>,
    audio: Mutex<BoundedQueue<AudioChunk>>,
    video_ready: Condvar,
    audio_ready: Condvar,
}

impl CaptureChannels {
    fn new() -> Self {
        Self {
            // Capacity 1 video (strictly newest frame, zero capture backlog)
            // and capacity 8 audio (~160 ms safety cushion so OS scheduler jitter
            // never drops an audio chunk and causes audible pops/jitter).
            video: Mutex::new(BoundedQueue::new(1)),
            audio: Mutex::new(BoundedQueue::new(8)),
            video_ready: Condvar::new(),
            audio_ready: Condvar::new(),
        }
    }

    fn push_video(&self, frame: VideoFrame) {
        if let Ok(mut queue) = self.video.lock() {
            queue.push(frame);
        }
        self.video_ready.notify_one();
    }

    fn next_video(&self, timeout: Duration) -> Option<VideoFrame> {
        let deadline = Instant::now() + timeout;
        let mut queue = self.video.lock().ok()?;
        loop {
            if let Some(frame) = queue.pop() {
                return Some(frame);
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return None;
            }
            let (guard, result) = self.video_ready.wait_timeout(queue, remaining).ok()?;
            queue = guard;
            if result.timed_out() {
                return queue.pop();
            }
        }
    }

    fn push_audio(&self, chunk: AudioChunk) {
        if let Ok(mut queue) = self.audio.lock() {
            queue.push(chunk);
        }
        self.audio_ready.notify_one();
    }

    fn next_audio(&self, timeout: Duration) -> Option<AudioChunk> {
        let deadline = Instant::now() + timeout;
        let mut queue = self.audio.lock().ok()?;
        loop {
            if let Some(chunk) = queue.pop() {
                return Some(chunk);
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return None;
            }
            let (guard, result) = self.audio_ready.wait_timeout(queue, remaining).ok()?;
            queue = guard;
            if result.timed_out() {
                return queue.pop();
            }
        }
    }
}

#[derive(Default)]
pub(crate) struct FrameOutputIvars {
    sink_id: Cell<u64>,
}

define_class!(
    #[unsafe(super(NSObject))]
    #[ivars = FrameOutputIvars]
    #[name = "ARRemoteFrameOutput"]
    pub(crate) struct FrameOutput;

    unsafe impl NSObjectProtocol for FrameOutput {}

    unsafe impl SCStreamOutput for FrameOutput {
        #[unsafe(method(stream:didOutputSampleBuffer:ofType:))]
        #[allow(non_snake_case)]
        unsafe fn stream_didOutputSampleBuffer_ofType(
            &self,
            _stream: &SCStream,
            sample_buffer: &CMSampleBuffer,
            kind: SCStreamOutputType,
        ) {
            let id = self.ivars().sink_id.get();
            let channels = sinks()
                .lock()
                .ok()
                .and_then(|map| map.get(&id).cloned());
            if let Some(channels) = channels {
                if kind == SCStreamOutputType::Screen {
                    if let Some(frame) = video_frame_from_buffer(sample_buffer) {
                        channels.push_video(frame);
                    }
                } else if kind == SCStreamOutputType::Audio {
                    if let Some(chunk) = audio_chunk_from_buffer(sample_buffer) {
                        channels.push_audio(chunk);
                    }
                }
            }
        }
    }
);

impl FrameOutput {
    fn new(sink_id: u64) -> Retained<Self> {
        let this = Self::alloc().set_ivars(FrameOutputIvars {
            sink_id: Cell::new(sink_id),
        });
        unsafe { objc2::msg_send![super(this), init] }
    }
}

/// Screen Recording permission status (TCC) for the current process.
pub fn screen_capture_permission() -> bool {
    objc2_core_graphics::CGPreflightScreenCaptureAccess()
}

/// Prompt macOS to register this app in Privacy & Security -> Screen Recording.
pub fn request_screen_capture_permission() -> bool {
    objc2_core_graphics::CGRequestScreenCaptureAccess()
}

fn now_us() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_micros() as i64)
        .unwrap_or_default()
}

unsafe fn video_frame_from_buffer(buffer: &CMSampleBuffer) -> Option<VideoFrame> {
    let image = buffer.image_buffer()?;
    let pixel_buffer: &CVPixelBuffer = &image;
    let format_type = CVPixelBufferGetPixelFormatType(pixel_buffer);
    let nv12_video = u32::from_be_bytes(*b"420v");
    let nv12_full = u32::from_be_bytes(*b"420f");
    let format = if format_type == nv12_video || format_type == nv12_full {
        PixelFormat::Nv12
    } else {
        PixelFormat::Bgra
    };
    let width = CVPixelBufferGetWidth(pixel_buffer) as u32;
    let height = CVPixelBufferGetHeight(pixel_buffer) as u32;
    if width == 0 || height == 0 {
        return None;
    }
    let planes = CVPixelBufferGetPlaneCount(pixel_buffer);

    // Lock read-only (flag = 1) so GPU/IOSurface avoids unnecessary writeback.
    let lock_flags = CVPixelBufferLockFlags(1);
    CVPixelBufferLockBaseAddress(pixel_buffer, lock_flags);

    let data = if planes == 0 {
        // Non-planar pixel buffer (e.g. 32BGRA): strip GPU row-stride padding.
        let base = CVPixelBufferGetBaseAddress(pixel_buffer) as *const u8;
        let bytes_per_row = CVPixelBufferGetBytesPerRow(pixel_buffer);
        let row_bytes = (width as usize).saturating_mul(4);
        let mut out = Vec::with_capacity(row_bytes.saturating_mul(height as usize));
        if !base.is_null() && bytes_per_row >= row_bytes {
            for row in 0..(height as usize) {
                let start = base.add(row * bytes_per_row);
                out.extend_from_slice(std::slice::from_raw_parts(start, row_bytes));
            }
        }
        out
    } else {
        // Planar NV12: plane 0 = Y (width bytes/row), plane 1 = interleaved UV (width bytes/row).
        let mut out = Vec::with_capacity((width * height * 3 / 2) as usize);
        let valid_row_bytes = width as usize;
        for plane in 0..planes {
            let base = CVPixelBufferGetBaseAddressOfPlane(pixel_buffer, plane) as *const u8;
            if base.is_null() {
                continue;
            }
            let bytes_per_row = CVPixelBufferGetBytesPerRowOfPlane(pixel_buffer, plane);
            let plane_height = CVPixelBufferGetHeightOfPlane(pixel_buffer, plane);
            let copy_len = valid_row_bytes.min(bytes_per_row);
            for row in 0..plane_height {
                let start = base.add(row * bytes_per_row);
                out.extend_from_slice(std::slice::from_raw_parts(start, copy_len));
            }
        }
        out
    };

    CVPixelBufferUnlockBaseAddress(pixel_buffer, lock_flags);

    if data.is_empty() {
        return None;
    }

    Some(VideoFrame {
        width,
        height,
        format,
        data,
        pts_us: now_us(),
    })
}

unsafe fn audio_chunk_from_buffer(buffer: &CMSampleBuffer) -> Option<AudioChunk> {
    let block = buffer.data_buffer()?;
    let total_len = block.data_length();
    if total_len < 4 {
        return None;
    }

    // Safely copy all segments from CMBlockBuffer (ScreenCaptureKit uses
    // multi-segment block buffers for non-interleaved stereo audio).
    let mut raw = vec![0u8; total_len];
    let Some(dst) = NonNull::new(raw.as_mut_ptr().cast::<c_void>()) else {
        return None;
    };
    let status = block.copy_data_bytes(0, total_len, dst);
    if status != 0 {
        return None;
    }

    let (sample_rate_hz, channels, non_interleaved) = buffer
        .format_description()
        .and_then(|desc| {
            let ptr = CMAudioFormatDescriptionGetStreamBasicDescription(&desc);
            if ptr.is_null() {
                None
            } else {
                let asbd = *ptr;
                Some((
                    asbd.sample_rate.round() as u32,
                    asbd.channels_per_frame as u8,
                    (asbd.format_flags & AUDIO_FORMAT_FLAG_IS_NON_INTERLEAVED) != 0,
                ))
            }
        })
        .unwrap_or((48_000, 2, true));

    let floats: Vec<f32> = raw
        .chunks_exact(4)
        .map(|chunk| f32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]))
        .collect();
    if floats.is_empty() {
        return None;
    }

    let interleaved_stereo = match (channels, non_interleaved) {
        (2, true) => {
            // Non-interleaved stereo: [L0..L_{N-1}, R0..R_{N-1}] -> [L0, R0, L1, R1, ...]
            let frames = floats.len() / 2;
            let (left, right) = floats.split_at(frames);
            let mut out = Vec::with_capacity(frames * 2);
            for i in 0..frames {
                out.push(left[i]);
                out.push(right[i]);
            }
            out
        }
        (1, _) => {
            // Upmix mono to interleaved stereo for Opus stereo stream.
            let mut out = Vec::with_capacity(floats.len() * 2);
            for sample in floats {
                out.push(sample);
                out.push(sample);
            }
            out
        }
        _ => floats,
    };

    Some(AudioChunk {
        sample_rate_hz: if sample_rate_hz == 0 {
            48_000
        } else {
            sample_rate_hz
        },
        channels: 2,
        samples: interleaved_stereo,
        pts_us: now_us(),
    })
}

/// ScreenCaptureKit capturer. One stream supplies both screen video and
/// system audio; `start` is safe to call once per instance.
pub struct ScreenCaptureKitCapturer {
    sink_id: u64,
    channels: Arc<CaptureChannels>,
    width: u32,
    height: u32,
    fps: u32,
    stream: Option<Retained<SCStream>>,
    stream_config: Option<Retained<SCStreamConfiguration>>,
    output: Option<Retained<FrameOutput>>,
    video_queue: Option<DispatchRetained<DispatchQueue>>,
    audio_queue: Option<DispatchRetained<DispatchQueue>>,
    display_origin: (f64, f64),
    display_size: (u32, u32),
    last_crop: Option<CropRect>,
    last_crop_was_zoomed: bool,
    last_rect_update: Instant,
}

impl ScreenCaptureKitCapturer {
    pub fn new(width: u32, height: u32, fps: u32) -> Self {
        let sink_id = NEXT_SINK.fetch_add(1, Ordering::Relaxed);
        Self {
            sink_id,
            channels: Arc::new(CaptureChannels::new()),
            width,
            height,
            fps: fps.max(1),
            stream: None,
            stream_config: None,
            output: None,
            video_queue: None,
            audio_queue: None,
            display_origin: (0.0, 0.0),
            display_size: (width, height),
            last_crop: None,
            last_crop_was_zoomed: false,
            last_rect_update: Instant::now() - Duration::from_secs(1),
        }
    }

    /// Update hardware `SCStreamConfiguration.sourceRect` smoothly around the
    /// live macOS cursor whenever host zoom > 1.0x.
    pub fn sync_viewport(&mut self, viewport: &SharedViewport) {
        let (Some(stream), Some(config)) = (&self.stream, &self.stream_config) else {
            return;
        };
        let (dw, dh) = self.display_size;
        if dw < 2 || dh < 2 {
            return;
        }
        let cursor_norm = macos_cursor_normalized(self.display_origin, dw, dh);
        let (zoom, rect) = viewport.step_and_crop(dw, dh, cursor_norm);
        let is_zoomed = zoom > 1.001;

        if !is_zoomed {
            if self.last_crop_was_zoomed {
                unsafe {
                    config.setSourceRect(CGRect::ZERO);
                    stream.updateConfiguration_completionHandler(config, None);
                }
                self.last_crop = None;
                self.last_crop_was_zoomed = false;
                self.last_rect_update = Instant::now();
            }
            return;
        }

        if self.last_rect_update.elapsed() < Duration::from_millis(14) {
            return;
        }
        let moved_enough = match self.last_crop {
            Some(prev) => {
                prev.x.abs_diff(rect.x) >= 1
                    || prev.y.abs_diff(rect.y) >= 1
                    || prev.w.abs_diff(rect.w) >= 1
                    || prev.h.abs_diff(rect.h) >= 1
            }
            None => true,
        };
        if !moved_enough && self.last_crop_was_zoomed {
            return;
        }

        let cg_rect = CGRect::new(
            CGPoint::new(rect.x as f64, rect.y as f64),
            CGSize::new(rect.w as f64, rect.h as f64),
        );
        unsafe {
            config.setSourceRect(cg_rect);
            stream.updateConfiguration_completionHandler(config, None);
        }
        self.last_crop = Some(rect);
        self.last_crop_was_zoomed = true;
        self.last_rect_update = Instant::now();
    }

    /// Cloneable handle for pulling captured system audio on an independent
    /// audio encoder thread without competing for `&mut self` with video.
    pub fn audio_receiver(&self) -> AudioCaptureHandle {
        AudioCaptureHandle {
            channels: self.channels.clone(),
        }
    }

    /// Start one stream attempt. `want_nv12` requests native NV12 output;
    /// if rejected, callers retry with the default BGRA format before giving up.
    fn start_once(&mut self, filter: &SCContentFilter, want_nv12: bool) -> Result<(), CaptureError> {
        let config = unsafe { SCStreamConfiguration::new() };
        unsafe {
            config.setWidth(self.width as usize);
            config.setHeight(self.height as usize);
            config.setMinimumFrameInterval(CMTime::new(1, self.fps as i32));
            if want_nv12 {
                // kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ('420v', big-endian OSType)
                config.setPixelFormat(u32::from_be_bytes(*b"420v"));
            }
            config.setCapturesAudio(true);
            config.setSampleRate(48_000);
            config.setChannelCount(2);
            config.setShowsCursor(true);
            config.setQueueDepth(2);
        }

        let stream = unsafe {
            SCStream::initWithFilter_configuration_delegate(
                SCStream::alloc(),
                filter,
                &config,
                None,
            )
        };
        let output = FrameOutput::new(self.sink_id);
        let protocol = objc2::runtime::ProtocolObject::from_retained(output.clone());
        let video_queue = DispatchQueue::new("ar.remote.screen.video", None);
        let audio_queue = DispatchQueue::new("ar.remote.screen.audio", None);
        unsafe {
            stream
                .addStreamOutput_type_sampleHandlerQueue_error(
                    &protocol,
                    SCStreamOutputType::Screen,
                    Some(&video_queue),
                )
                .map_err(|e| CaptureError::DeviceLost(format!("SCStreamOutput screen: {e}")))?;
            stream
                .addStreamOutput_type_sampleHandlerQueue_error(
                    &protocol,
                    SCStreamOutputType::Audio,
                    Some(&audio_queue),
                )
                .map_err(|e| CaptureError::DeviceLost(format!("SCStreamOutput audio: {e}")))?;
        }

        let (start_tx, start_rx) = std::sync::mpsc::sync_channel(1);
        let done = RcBlock::new(move |error: *mut NSError| {
            let message = if error.is_null() {
                None
            } else {
                Some(format!("{:?}", unsafe { &*error }))
            };
            let _ = start_tx.send(message);
        });
        unsafe { stream.startCaptureWithCompletionHandler(Some(&done)) };
        match start_rx.recv_timeout(Duration::from_secs(5)) {
            Ok(None) => {}
            Ok(Some(error)) => {
                return Err(CaptureError::DeviceLost(format!("start capture: {error}")));
            }
            Err(_) => return Err(CaptureError::DeviceLost("start capture timeout".into())),
        }

        self.output = Some(output);
        self.video_queue = Some(video_queue);
        self.audio_queue = Some(audio_queue);
        self.stream = Some(stream);
        self.stream_config = Some(config);
        Ok(())
    }
}

fn macos_cursor_normalized(display_origin: (f64, f64), display_w: u32, display_h: u32) -> Option<(f32, f32)> {
    let event = objc2_core_graphics::CGEvent::new(None)?;
    let loc = objc2_core_graphics::CGEvent::location(Some(&event));
    let rel_x = (loc.x - display_origin.0) / f64::from(display_w.max(1));
    let rel_y = (loc.y - display_origin.1) / f64::from(display_h.max(1));
    Some((rel_x.clamp(0.0, 1.0) as f32, rel_y.clamp(0.0, 1.0) as f32))
}

/// Thread-safe receiver for system audio chunks produced by the same `SCStream`.
#[derive(Clone)]
pub struct AudioCaptureHandle {
    channels: Arc<CaptureChannels>,
}

impl AudioCaptureHandle {
    pub fn next_chunk(&self, timeout: Duration) -> Option<AudioChunk> {
        self.channels.next_audio(timeout)
    }
}

impl crate::AudioReceiver for AudioCaptureHandle {
    fn next_chunk(&self, timeout: Duration) -> Option<AudioChunk> {
        self.channels.next_audio(timeout)
    }
}

impl VideoCapturer for ScreenCaptureKitCapturer {
    fn start(&mut self, target: CaptureTarget) -> Result<(), CaptureError> {
        if self.stream.is_some() {
            return Err(CaptureError::DeviceLost("stream already started".into()));
        }
        sinks()
            .lock()
            .map_err(|_| CaptureError::DeviceLost("sink registry poisoned".into()))?
            .insert(self.sink_id, self.channels.clone());

        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        let block = RcBlock::new(
            move |content: *mut SCShareableContent, _error: *mut NSError| {
                let value = unsafe { Retained::retain(content) };
                let _ = tx.send(value);
            },
        );
        unsafe { SCShareableContent::getShareableContentWithCompletionHandler(&block) };
        let content = rx
            .recv_timeout(Duration::from_secs(5))
            .ok()
            .flatten()
            .ok_or_else(|| {
                CaptureError::PermissionDenied("Screen Recording permission missing".into())
            })?;

        let displays = unsafe { content.displays() };
        if displays.is_empty() {
            return Err(CaptureError::DeviceLost("no shareable displays found".into()));
        }
        let display_index = match target {
            CaptureTarget::FullDisplay(index) => (index as usize).min(displays.len() - 1),
            CaptureTarget::Window(_) => 0,
        };
        let display: Retained<SCDisplay> = displays.objectAtIndex(display_index);
        let frame = unsafe { display.frame() };
        if frame.size.width >= 2.0 && frame.size.height >= 2.0 {
            self.display_origin = (frame.origin.x, frame.origin.y);
            self.display_size = (frame.size.width.round() as u32, frame.size.height.round() as u32);
        }
        let excluded: Retained<NSArray<objc2_screen_capture_kit::SCWindow>> = NSArray::new();
        let filter = unsafe {
            SCContentFilter::initWithDisplay_excludingWindows(
                SCContentFilter::alloc(),
                &display,
                &excluded,
            )
        };

        let mut last_error = CaptureError::DeviceLost("no capture format available".into());
        for want_nv12 in [true, false] {
            match self.start_once(&filter, want_nv12) {
                Ok(()) => return Ok(()),
                Err(error) => last_error = error,
            }
        }
        Err(last_error)
    }

    fn next_frame(&mut self, timeout: Duration) -> Option<VideoFrame> {
        self.channels.next_video(timeout)
    }

    fn stop(&mut self) {
        if let Some(stream) = self.stream.take() {
            let done = RcBlock::new(|_error: *mut NSError| {});
            unsafe { stream.stopCaptureWithCompletionHandler(Some(&done)) };
        }
        self.output = None;
        self.video_queue = None;
        self.audio_queue = None;
        self.stream_config = None;
        self.last_crop = None;
        self.last_crop_was_zoomed = false;
        if let Ok(mut map) = sinks().lock() {
            map.remove(&self.sink_id);
        }
    }
}

impl AudioCapturer for ScreenCaptureKitCapturer {
    fn start(&mut self) -> Result<(), CaptureError> {
        if self.stream.is_none() {
            Err(CaptureError::NotInitialized)
        } else {
            Ok(())
        }
    }

    fn next_chunk(&mut self, timeout: Duration) -> Option<AudioChunk> {
        self.channels.next_audio(timeout)
    }

    fn stop(&mut self) {
        VideoCapturer::stop(self);
    }
}
