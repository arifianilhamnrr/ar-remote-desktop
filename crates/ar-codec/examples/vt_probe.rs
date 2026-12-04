//! Manual VideoToolbox hardware probe on the Hackintosh.

use std::time::Duration;

fn main() {
    match ar_codec::probe_with_timing(1280, 720, Duration::from_millis(100)) {
        Ok(elapsed) => println!("VT-HW OK in {}ms", elapsed.as_millis()),
        Err(error) => {
            println!("VT-HW UNAVAILABLE: {error}");
        }
    }
}
