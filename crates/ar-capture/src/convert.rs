//! Cross-platform pixel & audio conversion helpers shared by Linux and Windows
//! capture backends (always compiled and unit-tested on every OS).

/// Nearest-neighbor scale + RGBA8 -> BGRA8 channel swap into an exact
/// `dst_w x dst_h` tightly-packed buffer for `SoftwareH264Encoder`.
pub fn scale_rgba_to_bgra(
    src: &[u8],
    src_w: u32,
    src_h: u32,
    dst_w: u32,
    dst_h: u32,
) -> Option<Vec<u8>> {
    let sw = src_w as usize;
    let sh = src_h as usize;
    let dw = dst_w as usize;
    let dh = dst_h as usize;
    if sw == 0 || sh == 0 || dw == 0 || dh == 0 {
        return None;
    }
    if src.len() < sw.checked_mul(sh)?.checked_mul(4)? {
        return None;
    }

    let mut out = vec![0u8; dw.checked_mul(dh)?.checked_mul(4)?];

    if sw == dw && sh == dh {
        for (dst_px, src_px) in out.chunks_exact_mut(4).zip(src.chunks_exact(4)) {
            dst_px[0] = src_px[2]; // B
            dst_px[1] = src_px[1]; // G
            dst_px[2] = src_px[0]; // R
            dst_px[3] = src_px[3]; // A
        }
        return Some(out);
    }

    let x_map: Vec<usize> = (0..dw).map(|x| (x * sw) / dw).collect();
    for dy in 0..dh {
        let sy = (dy * sh) / dh;
        let src_row = sy * sw * 4;
        let dst_row = dy * dw * 4;
        for (dx, &sx) in x_map.iter().enumerate() {
            let si = src_row + sx * 4;
            let di = dst_row + dx * 4;
            out[di] = src[si + 2]; // B
            out[di + 1] = src[si + 1]; // G
            out[di + 2] = src[si]; // R
            out[di + 3] = src[si + 3]; // A
        }
    }
    Some(out)
}

/// Convert interleaved PCM f32 audio from arbitrary sample rate & channel count
/// into 48 kHz interleaved stereo (`2 ch`) f32 samples for `OpusAudioEncoder`.
pub fn resample_to_48k_stereo(samples: &[f32], src_rate: u32, src_channels: u16) -> Vec<f32> {
    let ch = src_channels as usize;
    if samples.is_empty() || src_rate == 0 || ch == 0 {
        return Vec::new();
    }
    let src_frames = samples.len() / ch;
    if src_frames == 0 {
        return Vec::new();
    }

    // Fast path: already 48 kHz stereo.
    if src_rate == 48_000 && ch == 2 {
        return samples[..src_frames * 2].to_vec();
    }

    let dst_frames = ((src_frames as u64 * 48_000) / u64::from(src_rate)).max(1) as usize;
    let mut out = Vec::with_capacity(dst_frames * 2);

    if src_rate == 48_000 {
        for f in 0..src_frames {
            let base = f * ch;
            let l = samples[base];
            let r = if ch >= 2 { samples[base + 1] } else { l };
            out.push(l);
            out.push(r);
        }
        return out;
    }

    let ratio = src_rate as f64 / 48_000.0;
    for df in 0..dst_frames {
        let pos = df as f64 * ratio;
        let idx0 = (pos.floor() as usize).min(src_frames - 1);
        let idx1 = (idx0 + 1).min(src_frames - 1);
        let frac = (pos - idx0 as f64) as f32;

        let b0 = idx0 * ch;
        let b1 = idx1 * ch;
        let l0 = samples[b0];
        let r0 = if ch >= 2 { samples[b0 + 1] } else { l0 };
        let l1 = samples[b1];
        let r1 = if ch >= 2 { samples[b1 + 1] } else { l1 };

        out.push(l0 + (l1 - l0) * frac);
        out.push(r0 + (r1 - r0) * frac);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scale_rgba_to_bgra_swaps_channels_and_scales() {
        // 2x2 RGBA: top-left red (255,0,0,255), rest green (0,255,0,255)
        let rgba = vec![
            255, 0, 0, 255, 0, 255, 0, 255, // row 0
            0, 255, 0, 255, 0, 255, 0, 255, // row 1
        ];
        let same = scale_rgba_to_bgra(&rgba, 2, 2, 2, 2).unwrap();
        assert_eq!(&same[0..4], &[0, 0, 255, 255]); // Red -> BGRA
        assert_eq!(&same[4..8], &[0, 255, 0, 255]); // Green -> BGRA

        let down = scale_rgba_to_bgra(&rgba, 2, 2, 1, 1).unwrap();
        assert_eq!(down.len(), 4);
        assert_eq!(&down[0..4], &[0, 0, 255, 255]);
    }

    #[test]
    fn resample_handles_mono_and_44100hz() {
        let mono_48k = vec![0.25f32; 480];
        let stereo = resample_to_48k_stereo(&mono_48k, 48_000, 1);
        assert_eq!(stereo.len(), 960);
        assert_eq!(stereo[0], 0.25);
        assert_eq!(stereo[1], 0.25);

        let stereo_44k = vec![0.5f32; 441 * 2];
        let resampled = resample_to_48k_stereo(&stereo_44k, 44_100, 2);
        assert_eq!(resampled.len(), 480 * 2);
        assert!((resampled[0] - 0.5).abs() < 1e-4);
    }
}
