//! Manual OpenH264 fallback probe at 720p.

use ar_capture::{PixelFormat, VideoFrame};
use ar_codec::software::SoftwareEncoderConfig;
use ar_codec::{SoftwareH264Encoder, VideoEncoder};

fn main() {
    let budget = SoftwareEncoderConfig::from_cpu_budget(8);
    eprintln!("threads={}", budget.max_threads);
    let mut encoder = SoftwareH264Encoder::new(1280, 720, 30, 4500, budget).expect("encoder");
    let frame = VideoFrame {
        width: 1280,
        height: 720,
        format: PixelFormat::Bgra,
        data: vec![80; (1280 * 720 * 4) as usize],
        pts_us: 0,
    };
    let started = std::time::Instant::now();
    match encoder.encode(frame) {
        Ok(Some(packet)) => println!(
            "encoded {} bytes keyframe={} in {}ms",
            packet.data.len(),
            packet.is_keyframe,
            started.elapsed().as_millis()
        ),
        Ok(None) => println!("no packet"),
        Err(error) => println!("error: {error}"),
    }
}
