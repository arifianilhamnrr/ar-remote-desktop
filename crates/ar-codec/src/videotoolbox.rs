//! macOS VideoToolbox hardware-encoder probe (F-02).
//!
//! The probe creates a compression session that *requires* a hardware
//! encoder. On AMD APU Hackintoshes this call fails (or takes too long) even
//! though Metal rendering works, so the caller falls back to software.

use crate::CodecError;
use objc2::rc::Retained;
use objc2_core_foundation::{CFBoolean, CFDictionary, CFString, kCFBooleanTrue};
use objc2_core_media::kCMVideoCodecType_H264;
use objc2_video_toolbox::VTCompressionSession;
use objc2_video_toolbox::kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder;
use std::ptr::NonNull;
use std::time::Duration;

/// Create a hardware-only H.264 session and prepare it for one frame.
///
/// Returns `Ok(())` only when VideoToolbox reports a usable hardware encoder.
pub fn probe_hardware_encoder(width: i32, height: i32) -> Result<(), CodecError> {
    let enabled = unsafe { kCFBooleanTrue }.ok_or_else(|| {
        CodecError::HardwareUnavailable("CFBoolean true unavailable".into())
    })?;
    let key = unsafe { kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder };
    let specification =
        CFDictionary::<CFString, CFBoolean>::from_slices(&[key], &[enabled]);
    // The VideoToolbox API takes an opaque CFDictionary; the typed dictionary
    // has the same representation, so cast the reference.
    let specification_ref: &objc2_core_foundation::CFDictionary = unsafe {
        &*((&*specification as *const CFDictionary<CFString, CFBoolean>)
            as *const objc2_core_foundation::CFDictionary)
    };

    let mut raw: *mut VTCompressionSession = std::ptr::null_mut();
    let out = NonNull::new(&mut raw)
        .ok_or_else(|| CodecError::HardwareUnavailable("null session pointer".into()))?;
    let status = unsafe {
        VTCompressionSession::create(
            None,
            width,
            height,
            kCMVideoCodecType_H264,
            Some(specification_ref),
            None,
            None,
            None,
            std::ptr::null_mut(),
            out,
        )
    };
    if status != 0 {
        return Err(CodecError::HardwareUnavailable(format!(
            "VTCompressionSessionCreate status {status}"
        )));
    }
    let session = unsafe { Retained::from_raw(raw) }
        .ok_or_else(|| CodecError::HardwareUnavailable("null compression session".into()))?;
    let prepare_status = unsafe { session.prepare_to_encode_frames() };
    unsafe { session.invalidate() };
    if prepare_status != 0 {
        return Err(CodecError::HardwareUnavailable(format!(
            "prepareToEncodeFrames status {prepare_status}"
        )));
    }
    Ok(())
}

/// Probe result including elapsed time, used by `EncoderProbe`'s latency gate.
pub fn probe_with_timing(
    width: i32,
    height: i32,
    max_latency: Duration,
) -> Result<Duration, CodecError> {
    let started = std::time::Instant::now();
    probe_hardware_encoder(width, height)?;
    let elapsed = started.elapsed();
    if elapsed <= max_latency {
        Ok(elapsed)
    } else {
        Err(CodecError::HardwareUnavailable(format!(
            "hardware probe took {}ms (> {}ms)",
            elapsed.as_millis(),
            max_latency.as_millis()
        )))
    }
}
