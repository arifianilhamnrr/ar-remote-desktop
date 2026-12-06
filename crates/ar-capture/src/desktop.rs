//! Cross-platform Linux (Wayland/PipeWire + X11) & Windows (DXGI + WASAPI Loopback)
//! screen and system audio capturer (`F-04`, `F-05`, `F-08`).

use crate::convert::{crop_and_scale_rgba_to_bgra, resample_to_48k_stereo};
use crate::queue::BoundedQueue;
use crate::viewport::SharedViewport;
use crate::{
    AudioChunk, AudioReceiver, CaptureError, CaptureTarget, PixelFormat, VideoCapturer, VideoFrame,
};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{Sample, SampleFormat};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

struct SharedChannels {
    video: Mutex<BoundedQueue<VideoFrame>>,
    video_ready: Condvar,
    audio: Mutex<BoundedQueue<AudioChunk>>,
    audio_ready: Condvar,
}

impl SharedChannels {
    fn new() -> Self {
        Self {
            video: Mutex::new(BoundedQueue::new(1)),
            video_ready: Condvar::new(),
            audio: Mutex::new(BoundedQueue::new(8)),
            audio_ready: Condvar::new(),
        }
    }

    fn push_video(&self, frame: VideoFrame) {
        if let Ok(mut q) = self.video.lock() {
            q.push(frame);
            self.video_ready.notify_one();
        }
    }

    fn next_video(&self, timeout: Duration) -> Option<VideoFrame> {
        let mut q = self.video.lock().ok()?;
        if let Some(frame) = q.pop() {
            return Some(frame);
        }
        let (mut q, _) = self.video_ready.wait_timeout(q, timeout).ok()?;
        q.pop()
    }

    fn push_audio(&self, chunk: AudioChunk) {
        if let Ok(mut q) = self.audio.lock() {
            q.push(chunk);
            self.audio_ready.notify_one();
        }
    }

    fn next_audio(&self, timeout: Duration) -> Option<AudioChunk> {
        let mut q = self.audio.lock().ok()?;
        if let Some(chunk) = q.pop() {
            return Some(chunk);
        }
        let (mut q, _) = self.audio_ready.wait_timeout(q, timeout).ok()?;
        q.pop()
    }
}

#[derive(Clone)]
pub struct DesktopAudioHandle {
    channels: Arc<SharedChannels>,
}

impl AudioReceiver for DesktopAudioHandle {
    fn next_chunk(&self, timeout: Duration) -> Option<AudioChunk> {
        self.channels.next_audio(timeout)
    }
}

pub struct DesktopCapturer {
    width: u32,
    height: u32,
    fps: u32,
    viewport: SharedViewport,
    channels: Arc<SharedChannels>,
    stop_flag: Arc<AtomicBool>,
    video_thread: Option<JoinHandle<()>>,
    audio_thread: Option<JoinHandle<()>>,
}

impl DesktopCapturer {
    pub fn new(width: u32, height: u32, fps: u32) -> Self {
        Self::new_with_viewport(width, height, fps, SharedViewport::new())
    }

    pub fn new_with_viewport(width: u32, height: u32, fps: u32, viewport: SharedViewport) -> Self {
        Self {
            width,
            height,
            fps: fps.clamp(15, 60),
            viewport,
            channels: Arc::new(SharedChannels::new()),
            stop_flag: Arc::new(AtomicBool::new(false)),
            video_thread: None,
            audio_thread: None,
        }
    }

    pub fn sync_viewport(&mut self, _viewport: &SharedViewport) {
        // DesktopCapturer reads the shared viewport directly on its capture thread.
    }

    pub fn audio_receiver(&self) -> DesktopAudioHandle {
        DesktopAudioHandle {
            channels: self.channels.clone(),
        }
    }
}

#[cfg(target_os = "windows")]
fn desktop_cursor_normalized(mon_x: i32, mon_y: i32, mon_w: u32, mon_h: u32) -> Option<(f32, f32)> {
    #[repr(C)]
    struct Point {
        x: i32,
        y: i32,
    }
    extern "system" {
        fn GetCursorPos(lp_point: *mut Point) -> i32;
    }
    let mut pt = Point { x: 0, y: 0 };
    if unsafe { GetCursorPos(&mut pt) } == 0 {
        return None;
    }
    let rx = (pt.x - mon_x) as f32 / mon_w.max(1) as f32;
    let ry = (pt.y - mon_y) as f32 / mon_h.max(1) as f32;
    Some((rx.clamp(0.0, 1.0), ry.clamp(0.0, 1.0)))
}

#[cfg(target_os = "linux")]
fn desktop_cursor_normalized(mon_x: i32, mon_y: i32, mon_w: u32, mon_h: u32) -> Option<(f32, f32)> {
    // Fast native Wayland Hyprland IPC UNIX socket (`< 0.1 ms`, zero subprocess!).
    if let (Ok(sig), Ok(runtime)) = (
        std::env::var("HYPRLAND_INSTANCE_SIGNATURE"),
        std::env::var("XDG_RUNTIME_DIR"),
    ) {
        use std::io::{Read, Write};
        use std::os::unix::net::UnixStream;
        let sock_path = format!("{runtime}/hypr/{sig}/.socket.sock");
        if let Ok(mut stream) = UnixStream::connect(&sock_path) {
            let _ = stream.set_read_timeout(Some(Duration::from_millis(10)));
            if stream.write_all(b"cursorpos").is_ok() {
                let mut reply = String::new();
                if stream.read_to_string(&mut reply).is_ok() {
                    let mut parts = reply.trim().split(',');
                    if let (Some(xs), Some(ys)) = (parts.next(), parts.next()) {
                        if let (Ok(cx), Ok(cy)) = (xs.trim().parse::<f32>(), ys.trim().parse::<f32>()) {
                            let rx = (cx - mon_x as f32) / mon_w.max(1) as f32;
                            let ry = (cy - mon_y as f32) / mon_h.max(1) as f32;
                            return Some((rx.clamp(0.0, 1.0), ry.clamp(0.0, 1.0)));
                        }
                    }
                }
            }
        }
    }
    None
}

fn now_us() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_micros() as i64)
}

fn push_cpal_samples<T: Sample>(
    data: &[T],
    src_rate: u32,
    src_channels: u16,
    channels: &SharedChannels,
) where
    f32: cpal::FromSample<T>,
{
    let f32_samples: Vec<f32> = data.iter().copied().map(f32::from_sample).collect();
    let stereo = resample_to_48k_stereo(&f32_samples, src_rate, src_channels);
    if !stereo.is_empty() {
        channels.push_audio(AudioChunk {
            sample_rate_hz: 48_000,
            channels: 2,
            samples: stereo,
            pts_us: now_us(),
        });
    }
}

fn spawn_audio_capture(
    channels: Arc<SharedChannels>,
    stop_flag: Arc<AtomicBool>,
) -> JoinHandle<()> {
    std::thread::spawn(move || {
        let host = cpal::default_host();

        // Windows: WASAPI loopback via default output device.
        // Linux: PipeWire/PulseAudio monitor source, falling back to default input.
        #[cfg(target_os = "windows")]
        let chosen = host.default_output_device().and_then(|dev| {
            let cfg = dev.default_output_config().ok()?;
            Some((dev, cfg))
        });

        #[cfg(target_os = "linux")]
        let chosen = {
            let monitor = host.input_devices().ok().and_then(|mut devs| {
                devs.find(|d| {
                    d.name()
                        .map(|n| {
                            let low = n.to_lowercase();
                            low.contains("monitor") || low.contains("pipewire") || low.contains("pulse")
                        })
                        .unwrap_or(false)
                })
            });
            monitor
                .or_else(|| host.default_input_device())
                .and_then(|dev| {
                    let cfg = dev.default_input_config().ok()?;
                    Some((dev, cfg))
                })
        };

        let Some((device, supported)) = chosen else {
            eprintln!("[ar-capture] no desktop audio capture device found");
            return;
        };

        let sample_format = supported.sample_format();
        let config: cpal::StreamConfig = supported.into();
        let src_rate = config.sample_rate.0;
        let src_channels = config.channels;
        let ch_ref = channels.clone();
        let err_fn = |err| eprintln!("[ar-capture] audio stream error: {err}");

        let stream_res = match sample_format {
            SampleFormat::F32 => device.build_input_stream(
                &config,
                move |data: &[f32], _| push_cpal_samples(data, src_rate, src_channels, &ch_ref),
                err_fn,
                None,
            ),
            SampleFormat::I16 => device.build_input_stream(
                &config,
                move |data: &[i16], _| push_cpal_samples(data, src_rate, src_channels, &ch_ref),
                err_fn,
                None,
            ),
            SampleFormat::U16 => device.build_input_stream(
                &config,
                move |data: &[u16], _| push_cpal_samples(data, src_rate, src_channels, &ch_ref),
                err_fn,
                None,
            ),
            other => {
                eprintln!("[ar-capture] unsupported audio sample format: {other:?}");
                return;
            }
        };

        let Ok(stream) = stream_res else {
            eprintln!("[ar-capture] failed to build desktop audio stream");
            return;
        };
        if let Err(err) = stream.play() {
            eprintln!("[ar-capture] failed to start audio stream: {err}");
            return;
        }
        println!(
            "[ar-capture] desktop audio active ({src_rate} Hz, {src_channels} ch -> 48kHz stereo)"
        );
        while !stop_flag.load(Ordering::Acquire) {
            std::thread::sleep(Duration::from_millis(80));
        }
        drop(stream);
    })
}

impl VideoCapturer for DesktopCapturer {
    fn start(&mut self, target: CaptureTarget) -> Result<(), CaptureError> {
        let monitors =
            xcap::Monitor::all().map_err(|e| CaptureError::DeviceLost(format!("xcap: {e}")))?;
        if monitors.is_empty() {
            return Err(CaptureError::DeviceLost("no displays found".into()));
        }
        let index = match target {
            CaptureTarget::FullDisplay(idx) => idx as usize,
            CaptureTarget::Window(_) => 0,
        };
        if index >= monitors.len() {
            return Err(CaptureError::DeviceLost(format!(
                "display index {index} not found"
            )));
        }
        drop(monitors);

        self.stop_flag.store(false, Ordering::Release);
        let stop = self.stop_flag.clone();
        let channels = self.channels.clone();
        let viewport = self.viewport.clone();
        let dst_w = self.width;
        let dst_h = self.height;
        let fps = self.fps;
        let frame_interval = Duration::from_secs_f64(1.0 / f64::from(fps));

        self.audio_thread = Some(spawn_audio_capture(
            self.channels.clone(),
            self.stop_flag.clone(),
        ));

        self.video_thread = Some(std::thread::spawn(move || {
            // Re-acquire Monitor inside the worker thread because Win32 HMONITOR
            // inside `xcap::Monitor` is `!Send`.
            let Ok(monitors) = xcap::Monitor::all() else {
                eprintln!("[ar-capture] failed to enumerate monitors on capture thread");
                return;
            };
            let Some(monitor) = monitors.into_iter().nth(index) else {
                eprintln!("[ar-capture] display index {index} disappeared");
                return;
            };
            let mon_x = monitor.x().unwrap_or(0);
            let mon_y = monitor.y().unwrap_or(0);

            // Prefer continuous channel-based `video_recorder()` (PipeWire on Wayland / DXGI on Windows).
            if let Ok((recorder, rx)) = monitor.video_recorder() {
                if recorder.start().is_ok() {
                    let mut last_emit = Instant::now() - frame_interval;
                    while !stop.load(Ordering::Acquire) {
                        match rx.recv_timeout(Duration::from_millis(100)) {
                            Ok(frame) => {
                                if last_emit.elapsed() < frame_interval {
                                    continue;
                                }
                                last_emit = Instant::now();
                                let cursor =
                                    desktop_cursor_normalized(mon_x, mon_y, frame.width, frame.height);
                                let (_, crop) =
                                    viewport.step_and_crop(frame.width, frame.height, cursor);
                                if let Some(bgra) = crop_and_scale_rgba_to_bgra(
                                    &frame.raw,
                                    frame.width,
                                    frame.height,
                                    crop.x,
                                    crop.y,
                                    crop.w,
                                    crop.h,
                                    dst_w,
                                    dst_h,
                                ) {
                                    channels.push_video(VideoFrame {
                                        width: dst_w,
                                        height: dst_h,
                                        format: PixelFormat::Bgra,
                                        data: bgra,
                                        pts_us: now_us(),
                                    });
                                }
                            }
                            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => continue,
                            Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
                        }
                    }
                    let _ = recorder.stop();
                    return;
                }
            }

            // Fallback: paced `capture_image()` loop for X11/compositors without video_recorder.
            while !stop.load(Ordering::Acquire) {
                let tick = Instant::now();
                if let Ok(img) = monitor.capture_image() {
                    let (sw, sh) = img.dimensions();
                    let cursor = desktop_cursor_normalized(mon_x, mon_y, sw, sh);
                    let (_, crop) = viewport.step_and_crop(sw, sh, cursor);
                    if let Some(bgra) = crop_and_scale_rgba_to_bgra(
                        img.as_raw(),
                        sw,
                        sh,
                        crop.x,
                        crop.y,
                        crop.w,
                        crop.h,
                        dst_w,
                        dst_h,
                    ) {
                        channels.push_video(VideoFrame {
                            width: dst_w,
                            height: dst_h,
                            format: PixelFormat::Bgra,
                            data: bgra,
                            pts_us: now_us(),
                        });
                    }
                }
                let elapsed = tick.elapsed();
                if elapsed < frame_interval {
                    std::thread::sleep(frame_interval - elapsed);
                }
            }
        }));

        Ok(())
    }

    fn next_frame(&mut self, timeout: Duration) -> Option<VideoFrame> {
        self.channels.next_video(timeout)
    }

    fn stop(&mut self) {
        self.stop_flag.store(true, Ordering::Release);
        if let Some(handle) = self.video_thread.take() {
            let _ = handle.join();
        }
        if let Some(handle) = self.audio_thread.take() {
            let _ = handle.join();
        }
    }
}

impl Drop for DesktopCapturer {
    fn drop(&mut self) {
        self.stop();
    }
}
