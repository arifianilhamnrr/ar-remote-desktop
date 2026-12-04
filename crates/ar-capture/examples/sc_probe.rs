//! Manual ScreenCaptureKit probe: capture up to 3 frames for 5 seconds.
//! Requires Screen Recording permission for the calling terminal.

use ar_capture::{AudioCapturer, CaptureTarget, VideoCapturer};
use std::time::Duration;

fn main() {
    eprintln!(
        "SCREEN RECORDING PERMISSION: {}",
        ar_capture::macos::screen_capture_permission()
    );
    let mut capturer = ar_capture::ScreenCaptureKitCapturer::new(1280, 720, 30);
    match VideoCapturer::start(&mut capturer, CaptureTarget::FullDisplay(0)) {
        Ok(()) => {}
        Err(error) => {
            eprintln!("START ERROR: {error}");
            std::process::exit(1);
        }
    }
    let _ = AudioCapturer::start(&mut capturer);
    for index in 0..3 {
        match capturer.next_frame(Duration::from_secs(5)) {
            Some(frame) => println!(
                "FRAME {index}: {}x{} {:?} {} bytes",
                frame.width,
                frame.height,
                frame.format,
                frame.data.len()
            ),
            None => {
                eprintln!("NO FRAME (timeout)");
                break;
            }
        }
    }
    VideoCapturer::stop(&mut capturer);
}
