//! Live benchmark: VideoToolbox (HW & Auto) vs OpenH264 (Low Complexity) at 720p NV12.

use ar_capture::{PixelFormat, VideoFrame};
use ar_codec::software::SoftwareEncoderConfig;
use ar_codec::{SoftwareH264Encoder, VideoEncoder, VideoToolboxEncoder};
use std::time::{Duration, Instant};

fn make_nv12_frame(width: u32, height: u32, step: u8) -> VideoFrame {
    let mut data = vec![128u8; (width * height * 3 / 2) as usize];
    for i in 0..(width * height) as usize {
        data[i] = ((i as u8).wrapping_add(step)) ^ 0x55;
    }
    VideoFrame {
        width,
        height,
        format: PixelFormat::Nv12,
        data,
        pts_us: 0,
    }
}

fn bench(name: &str, enc: &mut dyn VideoEncoder) {
    let mut total = Duration::ZERO;
    let mut bytes = 0usize;
    let frames = 15u8;
    for i in 0..frames {
        let frame = make_nv12_frame(1280, 720, i * 17);
        let t0 = Instant::now();
        match enc.encode(frame) {
            Ok(Some(pkt)) => {
                let dt = t0.elapsed();
                if i > 0 {
                    total += dt;
                }
                bytes += pkt.data.len();
            }
            Ok(None) => println!("  [{name}] frame {i}: skipped"),
            Err(e) => {
                println!("  [{name}] frame {i} ERROR: {e}");
                return;
            }
        }
    }
    let avg_ms = total.as_secs_f64() * 1000.0 / f64::from(frames - 1);
    println!(
        "[{name}] mode={} avg={avg_ms:.2}ms/frame (~{:.1} max FPS) total_bytes={bytes}",
        enc.mode().badge(),
        1000.0 / avg_ms.max(0.01)
    );
}

fn main() {
    println!("=== 1280x720 NV12 Real Encoder Benchmark on Hackintosh ===");

    for require_hw in [true, false] {
        let label = if require_hw { "VT-HW-ONLY" } else { "VT-AUTO" };
        match VideoToolboxEncoder::new_verified(1280, 720, 30, 2500, require_hw, Duration::from_millis(100)) {
            Ok((mut vt, first_ms)) => {
                println!("[{label}] init+verify OK (frame2={:.2}ms)", first_ms.as_secs_f64() * 1000.0);
                bench(label, &mut vt);
            }
            Err(err) => println!("[{label}] unavailable: {err}"),
        }
    }

    let budget = SoftwareEncoderConfig::from_cpu_budget(8);
    match SoftwareH264Encoder::new(1280, 720, 30, 2500, budget) {
        Ok(mut sw) => bench("OpenH264-Low", &mut sw),
        Err(err) => println!("[OpenH264-Low] error: {err}"),
    }
}
