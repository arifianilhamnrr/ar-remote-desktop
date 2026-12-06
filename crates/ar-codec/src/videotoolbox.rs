//! macOS VideoToolbox hardware/native H.264 encoder & probe (F-02).
//!
//! Uses `VTCompressionSession` configured for ultra-low-latency streaming:
//! - `kVTVideoEncoderSpecification_EnableLowLatencyRateControl = true`
//! - `kVTCompressionPropertyKey_RealTime = true`
//! - `kVTCompressionPropertyKey_AllowFrameReordering = false` (no B-frames)
//! - `kVTProfileLevel_H264_Baseline_AutoLevel` (instant iOS VideoToolbox decode)
//! - Outputs Annex-B (`00 00 00 01`) NALUs with SPS/PPS prepended to keyframes.

use crate::{CodecError, EncodedPacket, VideoCodec, VideoEncoder};
use ar_capture::{PixelFormat, VideoFrame};
use ar_protocol::telemetry::EncoderMode;
use block2::RcBlock;
use objc2::rc::Retained;
use objc2_core_foundation::{
    kCFBooleanFalse, kCFBooleanTrue, CFArray, CFBoolean, CFDictionary, CFNumber, CFString,
};
use objc2_core_media::{kCMVideoCodecType_H264, CMFormatDescription, CMSampleBuffer, CMTime};
use objc2_core_video::{
    CVPixelBuffer, CVPixelBufferCreate, CVPixelBufferGetBaseAddress,
    CVPixelBufferGetBaseAddressOfPlane, CVPixelBufferGetBytesPerRow,
    CVPixelBufferGetBytesPerRowOfPlane, CVPixelBufferGetHeightOfPlane,
    CVPixelBufferLockBaseAddress, CVPixelBufferLockFlags, CVPixelBufferUnlockBaseAddress,
};
use objc2_video_toolbox::{
    kVTCompressionPropertyKey_AllowFrameReordering, kVTCompressionPropertyKey_AverageBitRate,
    kVTCompressionPropertyKey_DataRateLimits, kVTCompressionPropertyKey_ExpectedFrameRate,
    kVTCompressionPropertyKey_MaxFrameDelayCount, kVTCompressionPropertyKey_MaxKeyFrameInterval,
    kVTCompressionPropertyKey_ProfileLevel, kVTCompressionPropertyKey_RealTime,
    kVTEncodeFrameOptionKey_ForceKeyFrame, kVTProfileLevel_H264_Baseline_AutoLevel,
    kVTVideoEncoderSpecification_EnableLowLatencyRateControl,
    kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder, VTCompressionSession,
    VTEncodeInfoFlags, VTSession, VTSessionSetProperty,
};
use std::ffi::c_void;
use std::ptr::NonNull;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

extern "C" {
    fn CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        video_desc: &CMFormatDescription,
        parameter_set_index: usize,
        parameter_set_pointer_out: *mut *const u8,
        parameter_set_size_out: *mut usize,
        parameter_set_count_out: *mut usize,
        nal_unit_header_length_out: *mut i32,
    ) -> i32;
}

/// Create a hardware-only H.264 session and prepare it for one frame.
pub fn probe_hardware_encoder(width: i32, height: i32) -> Result<(), CodecError> {
    let enabled = unsafe { kCFBooleanTrue }.ok_or_else(|| {
        CodecError::HardwareUnavailable("CFBoolean true unavailable".into())
    })?;
    let key = unsafe { kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder };
    let specification = CFDictionary::<CFString, CFBoolean>::from_slices(&[key], &[enabled]);
    let specification_ref: &CFDictionary = unsafe {
        &*((&*specification as *const CFDictionary<CFString, CFBoolean>) as *const CFDictionary)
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
    let started = Instant::now();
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

/// Real low-latency macOS VideoToolbox H.264 encoder.
pub struct VideoToolboxEncoder {
    session: Retained<VTCompressionSession>,
    width: u32,
    height: u32,
    fps: u8,
    bitrate_kbps: u32,
    hardware_required: bool,
    force_keyframe: bool,
    frame_index: i64,
}

impl VideoToolboxEncoder {
    /// Create a VideoToolbox session. When `require_hardware` is true, macOS
    /// must back it with hardware VCN/QSV/Apple Silicon acceleration; when
    /// false, macOS uses hardware if available or Apple's fast SIMD encoder.
    pub fn new(
        width: u32,
        height: u32,
        fps: u8,
        bitrate_kbps: u32,
        require_hardware: bool,
    ) -> Result<Self, CodecError> {
        let cf_true = unsafe { kCFBooleanTrue }.ok_or_else(|| {
            CodecError::HardwareUnavailable("CFBoolean true unavailable".into())
        })?;
        let req_hw_key =
            unsafe { kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder };
        let low_lat_key =
            unsafe { kVTVideoEncoderSpecification_EnableLowLatencyRateControl };

        // Prefer `EnableLowLatencyRateControl` (Apple Silicon), falling back cleanly
        // when the GPU encoder (e.g. AMD VCN on Intel/Hackintosh) rejects it (-12903).
        let mut raw: *mut VTCompressionSession = std::ptr::null_mut();
        let mut last_status = -1;
        for use_low_latency_rc in [true, false] {
            let hw_spec = match (require_hardware, use_low_latency_rc) {
                    (true, true) => Some(CFDictionary::<CFString, CFBoolean>::from_slices(
                        &[req_hw_key, low_lat_key],
                        &[cf_true, cf_true],
                    )),
                    (true, false) => Some(CFDictionary::<CFString, CFBoolean>::from_slices(
                        &[req_hw_key],
                        &[cf_true],
                    )),
                    (false, true) => Some(CFDictionary::<CFString, CFBoolean>::from_slices(
                        &[low_lat_key],
                        &[cf_true],
                    )),
                    (false, false) => None,
                };
            let spec_ref: Option<&CFDictionary> = hw_spec.as_ref().map(|spec| unsafe {
                &*((&**spec as *const CFDictionary<CFString, CFBoolean>) as *const CFDictionary)
            });

            raw = std::ptr::null_mut();
            let out = NonNull::new(&mut raw)
                .ok_or_else(|| CodecError::HardwareUnavailable("null session pointer".into()))?;
            last_status = unsafe {
                VTCompressionSession::create(
                    None,
                    width as i32,
                    height as i32,
                    kCMVideoCodecType_H264,
                    spec_ref,
                    None,
                    None,
                    None,
                    std::ptr::null_mut(),
                    out,
                )
            };
            if last_status == 0 && !raw.is_null() {
                break;
            }
        }
        if last_status != 0 {
            return Err(CodecError::HardwareUnavailable(format!(
                "VTCompressionSessionCreate(hw={require_hardware}) status {last_status}"
            )));
        }
        let session = unsafe { Retained::from_raw(raw) }
            .ok_or_else(|| CodecError::HardwareUnavailable("null compression session".into()))?;

        unsafe {
            let vt_sess: &VTSession = &session;
            let cf_false = kCFBooleanFalse.ok_or_else(|| {
                CodecError::HardwareUnavailable("CFBoolean false unavailable".into())
            })?;
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_RealTime,
                Some(cf_true.as_ref()),
            );
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_AllowFrameReordering,
                Some(cf_false.as_ref()),
            );
            let zero_delay = CFNumber::new_i32(0);
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_MaxFrameDelayCount,
                Some(zero_delay.as_ref()),
            );
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_ProfileLevel,
                Some(kVTProfileLevel_H264_Baseline_AutoLevel.as_ref()),
            );
            let fps_num = CFNumber::new_i32(i32::from(fps.max(1)));
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_ExpectedFrameRate,
                Some(fps_num.as_ref()),
            );
            let gop = CFNumber::new_i32(i32::from(fps.max(1)) * 2);
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_MaxKeyFrameInterval,
                Some(gop.as_ref()),
            );
            let bitrate_num = CFNumber::new_i32((bitrate_kbps.saturating_mul(1000)) as i32);
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_AverageBitRate,
                Some(bitrate_num.as_ref()),
            );
            // Soft peak rate cap (1.4x average bitrate per 1s) prevents sudden
            // scene-explosion spikes from starving audio RTP packets on 2.4 GHz Wi-Fi.
            let max_bytes_per_sec = ((bitrate_kbps as f64) * 1000.0 / 8.0 * 1.4).round() as i32;
            let limit_bytes = CFNumber::new_i32(max_bytes_per_sec.max(64_000));
            let limit_secs = CFNumber::new_f64(1.0);
            let limits = CFArray::<CFNumber>::from_retained_objects(&[limit_bytes, limit_secs]);
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_DataRateLimits,
                Some(limits.as_ref()),
            );
            let prep = session.prepare_to_encode_frames();
            if prep != 0 {
                session.invalidate();
                return Err(CodecError::HardwareUnavailable(format!(
                    "prepareToEncodeFrames status {prep}"
                )));
            }
        }

        Ok(Self {
            session,
            width,
            height,
            fps: fps.max(1),
            bitrate_kbps,
            hardware_required: require_hardware,
            force_keyframe: true,
            frame_index: 0,
        })
    }

    /// Create and verify with 2 real dummy frames so broken Hackintosh HW
    /// encoders are detected immediately and never produce black frames.
    /// Returns `(encoder, steady_frame_encode_duration)`.
    pub fn new_verified(
        width: u32,
        height: u32,
        fps: u8,
        bitrate_kbps: u32,
        require_hardware: bool,
        max_frame_time: Duration,
    ) -> Result<(Self, Duration), CodecError> {
        let mut enc = Self::new(width, height, fps, bitrate_kbps, require_hardware)?;
        let dummy = VideoFrame {
            width,
            height,
            format: PixelFormat::Nv12,
            data: vec![128u8; (width * height * 3 / 2) as usize],
            pts_us: 0,
        };
        // Warmup frame #1 (keyframe)
        let pkt1 = enc.encode(dummy.clone())?.ok_or_else(|| {
            CodecError::HardwareUnavailable("VT produced no output on warmup frame".into())
        })?;
        if pkt1.data.len() < 16 {
            return Err(CodecError::HardwareUnavailable(
                "VT warmup frame output too small".into(),
            ));
        }
        // Measure steady-state frame #2
        let started = Instant::now();
        let pkt2 = enc.encode(dummy)?.ok_or_else(|| {
            CodecError::HardwareUnavailable("VT produced no output on frame #2".into())
        })?;
        let elapsed = started.elapsed();
        if pkt2.data.is_empty() {
            return Err(CodecError::HardwareUnavailable(
                "VT frame #2 empty".into(),
            ));
        }
        if elapsed > max_frame_time {
            return Err(CodecError::HardwareUnavailable(format!(
                "VT steady-state frame took {}ms (> {}ms)",
                elapsed.as_millis(),
                max_frame_time.as_millis()
            )));
        }
        enc.request_keyframe();
        Ok((enc, elapsed))
    }

    fn build_pixel_buffer(&self, frame: &VideoFrame) -> Result<Retained<CVPixelBuffer>, CodecError> {
        let os_type = match frame.format {
            PixelFormat::Nv12 => u32::from_be_bytes(*b"420v"),
            PixelFormat::Bgra => u32::from_be_bytes(*b"BGRA"),
            other => {
                return Err(CodecError::InvalidFrame(format!(
                    "unsupported pixel format for VideoToolbox: {other:?}"
                )))
            }
        };

        let mut raw_pb: *mut CVPixelBuffer = std::ptr::null_mut();
        let out = NonNull::new(&mut raw_pb)
            .ok_or_else(|| CodecError::EncodingFailed("null pixel buffer out".into()))?;
        let status = unsafe {
            CVPixelBufferCreate(
                None,
                frame.width as usize,
                frame.height as usize,
                os_type,
                None,
                out,
            )
        };
        if status != 0 || raw_pb.is_null() {
            return Err(CodecError::EncodingFailed(format!(
                "CVPixelBufferCreate failed: {status}"
            )));
        }
        let pb = unsafe { Retained::from_raw(raw_pb) }
            .ok_or_else(|| CodecError::EncodingFailed("failed to retain CVPixelBuffer".into()))?;

        let (w, h) = (frame.width as usize, frame.height as usize);
        unsafe {
            CVPixelBufferLockBaseAddress(&pb, CVPixelBufferLockFlags(0));
            match frame.format {
                PixelFormat::Nv12 => {
                    let y_len = w * h;
                    let uv_len = w * (h / 2);
                    if frame.data.len() >= y_len + uv_len {
                        // Plane 0: Y
                        let y_base = CVPixelBufferGetBaseAddressOfPlane(&pb, 0) as *mut u8;
                        let y_stride = CVPixelBufferGetBytesPerRowOfPlane(&pb, 0);
                        let y_rows = CVPixelBufferGetHeightOfPlane(&pb, 0).min(h);
                        if !y_base.is_null() && y_stride >= w {
                            for row in 0..y_rows {
                                std::ptr::copy_nonoverlapping(
                                    frame.data.as_ptr().add(row * w),
                                    y_base.add(row * y_stride),
                                    w,
                                );
                            }
                        }
                        // Plane 1: interleaved UV
                        let uv_base = CVPixelBufferGetBaseAddressOfPlane(&pb, 1) as *mut u8;
                        let uv_stride = CVPixelBufferGetBytesPerRowOfPlane(&pb, 1);
                        let uv_rows = CVPixelBufferGetHeightOfPlane(&pb, 1).min(h / 2);
                        if !uv_base.is_null() && uv_stride >= w {
                            for row in 0..uv_rows {
                                std::ptr::copy_nonoverlapping(
                                    frame.data.as_ptr().add(y_len + row * w),
                                    uv_base.add(row * uv_stride),
                                    w,
                                );
                            }
                        }
                    }
                }
                PixelFormat::Bgra => {
                    let row_bytes = w * 4;
                    if frame.data.len() >= row_bytes * h {
                        let base = CVPixelBufferGetBaseAddress(&pb) as *mut u8;
                        let stride = CVPixelBufferGetBytesPerRow(&pb);
                        if !base.is_null() && stride >= row_bytes {
                            for row in 0..h {
                                std::ptr::copy_nonoverlapping(
                                    frame.data.as_ptr().add(row * row_bytes),
                                    base.add(row * stride),
                                    row_bytes,
                                );
                            }
                        }
                    }
                }
                _ => {}
            }
            CVPixelBufferUnlockBaseAddress(&pb, CVPixelBufferLockFlags(0));
        }

        Ok(pb)
    }
}

impl Drop for VideoToolboxEncoder {
    fn drop(&mut self) {
        unsafe {
            self.session.invalidate();
        }
    }
}

/// Extract Annex-B (`00 00 00 01`) H.264 access unit (with SPS/PPS on IDR) from
/// a VideoToolbox compressed `CMSampleBuffer`.
unsafe fn extract_annex_b(sample_buffer: &CMSampleBuffer) -> Option<(Vec<u8>, bool)> {
    let block = sample_buffer.data_buffer()?;
    let total_len = block.data_length();
    if total_len < 5 {
        return None;
    }

    let mut avcc = vec![0u8; total_len];
    let dst = NonNull::new(avcc.as_mut_ptr().cast::<c_void>())?;
    if block.copy_data_bytes(0, total_len, dst) != 0 {
        return None;
    }

    let mut is_keyframe = false;
    let mut nal_header_len = 4usize;
    let mut param_sets: Vec<u8> = Vec::new();

    // Check NAL types in AVCC stream first (NAL type 5 = IDR slice).
    let mut scan = 0usize;
    while scan + nal_header_len <= avcc.len() {
        let nalu_len = u32::from_be_bytes([
            avcc[scan],
            avcc[scan + 1],
            avcc[scan + 2],
            avcc[scan + 3],
        ]) as usize;
        scan += nal_header_len;
        if nalu_len == 0 || scan + nalu_len > avcc.len() {
            break;
        }
        let nal_type = avcc[scan] & 0x1F;
        if nal_type == 5 {
            is_keyframe = true;
        }
        scan += nalu_len;
    }

    // Prepend SPS + PPS parameter sets before every IDR keyframe so WebRTC
    // receivers can decode immediately without out-of-band SDP sprop.
    if is_keyframe {
        if let Some(desc) = sample_buffer.format_description() {
            let mut count = 0usize;
            let mut hdr_len = 4i32;
            let st = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                &desc,
                0,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                &mut count,
                &mut hdr_len,
            );
            if st == 0 {
                if hdr_len == 4 {
                    nal_header_len = 4;
                }
                for idx in 0..count {
                    let mut ptr: *const u8 = std::ptr::null();
                    let mut size = 0usize;
                    let s = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        &desc,
                        idx,
                        &mut ptr,
                        &mut size,
                        std::ptr::null_mut(),
                        std::ptr::null_mut(),
                    );
                    if s == 0 && !ptr.is_null() && size > 0 {
                        param_sets.extend_from_slice(&[0, 0, 0, 1]);
                        param_sets.extend_from_slice(std::slice::from_raw_parts(ptr, size));
                    }
                }
            }
        }
    }

    let mut annex_b = Vec::with_capacity(param_sets.len() + avcc.len() + 16);
    annex_b.extend_from_slice(&param_sets);

    let mut offset = 0usize;
    while offset + nal_header_len <= avcc.len() {
        let nalu_len = u32::from_be_bytes([
            avcc[offset],
            avcc[offset + 1],
            avcc[offset + 2],
            avcc[offset + 3],
        ]) as usize;
        offset += nal_header_len;
        if nalu_len == 0 || offset + nalu_len > avcc.len() {
            break;
        }
        annex_b.extend_from_slice(&[0, 0, 0, 1]);
        annex_b.extend_from_slice(&avcc[offset..offset + nalu_len]);
        offset += nalu_len;
    }

    if annex_b.is_empty() {
        None
    } else {
        Some((annex_b, is_keyframe))
    }
}

impl VideoEncoder for VideoToolboxEncoder {
    fn encode(&mut self, frame: VideoFrame) -> Result<Option<EncodedPacket>, CodecError> {
        if frame.width != self.width || frame.height != self.height {
            return Err(CodecError::InvalidFrame(format!(
                "expected {}x{}, got {}x{}",
                self.width, self.height, frame.width, frame.height
            )));
        }

        let pb = self.build_pixel_buffer(&frame)?;
        let pts = unsafe { CMTime::new(self.frame_index, i32::from(self.fps)) };
        let dur = unsafe { CMTime::new(1, i32::from(self.fps)) };
        self.frame_index += 1;

        let force_dict = if self.force_keyframe {
            self.force_keyframe = false;
            unsafe {
                kCFBooleanTrue.map(|cf_true| {
                    CFDictionary::<CFString, CFBoolean>::from_slices(
                        &[kVTEncodeFrameOptionKey_ForceKeyFrame],
                        &[cf_true],
                    )
                })
            }
        } else {
            None
        };
        let frame_props: Option<&CFDictionary> = force_dict.as_ref().map(|d| unsafe {
            &*((&**d as *const CFDictionary<CFString, CFBoolean>) as *const CFDictionary)
        });

        let result_slot: Arc<Mutex<Option<Result<(Vec<u8>, bool), CodecError>>>> =
            Arc::new(Mutex::new(None));
        let slot_cb = result_slot.clone();
        let handler = RcBlock::new(
            move |status: i32, _flags: VTEncodeInfoFlags, sbuf: *mut CMSampleBuffer| {
                let res = if status != 0 {
                    Err(CodecError::EncodingFailed(format!(
                        "VT output callback status {status}"
                    )))
                } else if sbuf.is_null() {
                    Err(CodecError::EncodingFailed("VT null sample buffer".into()))
                } else {
                    match unsafe { extract_annex_b(&*sbuf) } {
                        Some(pair) => Ok(pair),
                        None => Err(CodecError::EncodingFailed("VT empty Annex-B".into())),
                    }
                };
                if let Ok(mut guard) = slot_cb.lock() {
                    *guard = Some(res);
                }
            },
        );

        let mut info_flags = VTEncodeInfoFlags(0);
        let status = unsafe {
            self.session.encode_frame_with_output_handler(
                &pb,
                pts,
                dur,
                frame_props,
                &mut info_flags,
                &*handler as *const _ as *mut _,
            )
        };
        if status != 0 {
            return Err(CodecError::EncodingFailed(format!(
                "VTCompressionSessionEncodeFrame status {status}"
            )));
        }
        // Flush this single frame synchronously (since AllowFrameReordering = false,
        // VT completes immediately without multi-frame pipelining delay).
        let _ = unsafe { self.session.complete_frames(pts) };

        let output = result_slot
            .lock()
            .ok()
            .and_then(|mut guard| guard.take());
        match output {
            Some(Ok((data, is_keyframe))) => Ok(Some(EncodedPacket {
                codec: VideoCodec::H264,
                data,
                is_keyframe,
                pts_us: frame.pts_us,
                parameter_set: None,
            })),
            Some(Err(err)) => Err(err),
            None => Ok(None),
        }
    }

    fn request_keyframe(&mut self) {
        self.force_keyframe = true;
    }

    fn set_bitrate(&mut self, kbps: u32) {
        let clamped = kbps.clamp(500, 30_000);
        self.bitrate_kbps = clamped;
        unsafe {
            let vt_sess: &VTSession = &self.session;
            let bitrate_num = CFNumber::new_i32((clamped.saturating_mul(1000)) as i32);
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_AverageBitRate,
                Some(bitrate_num.as_ref()),
            );
            let max_bytes_per_sec = ((clamped as f64) * 1000.0 / 8.0 * 1.5).round() as i32;
            let limit_bytes = CFNumber::new_i32(max_bytes_per_sec.max(64_000));
            let limit_secs = CFNumber::new_f64(1.0);
            let limits = CFArray::<CFNumber>::from_retained_objects(&[limit_bytes, limit_secs]);
            let _ = VTSessionSetProperty(
                vt_sess,
                kVTCompressionPropertyKey_DataRateLimits,
                Some(limits.as_ref()),
            );
        }
    }

    fn mode(&self) -> EncoderMode {
        if self.hardware_required {
            EncoderMode::VideoToolboxHw
        } else {
            EncoderMode::SoftwareFast
        }
    }
}
