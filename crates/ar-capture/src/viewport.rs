//! Smooth host-side Viewport Zoom & Follow-Cursor engine.
//!
//! Designed for streaming a desktop screen to compact phone displays (e.g. iPhone SE)
//! when zooming on the host BEFORE encoding so text remains razor-sharp at full
//! stream resolution instead of blurring a client-side digital zoom.

use std::sync::{Arc, Mutex};

/// Ergonomic discrete zoom levels stepped by `Ctrl +` / `Ctrl -`.
pub const ZOOM_STEPS: &[f32] = &[1.0, 1.25, 1.5, 2.0, 2.5, 3.0, 4.0];

/// Integer crop rectangle in display coordinates (always clamped inside display bounds).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CropRect {
    pub x: u32,
    pub y: u32,
    pub w: u32,
    pub h: u32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ViewportState {
    /// Zoom factor (`1.0` = full display, `4.0` = 4× magnification).
    pub zoom: f32,
    /// When `true` and `zoom > 1.0`, the crop smoothly tracks the laptop cursor.
    pub follow_cursor: bool,
    /// Smoothed normalized viewport center X (`0.0..=1.0`).
    pub focus_x: f32,
    /// Smoothed normalized viewport center Y (`0.0..=1.0`).
    pub focus_y: f32,
}

impl Default for ViewportState {
    fn default() -> Self {
        Self {
            zoom: 1.0,
            follow_cursor: true,
            focus_x: 0.5,
            focus_y: 0.5,
        }
    }
}

/// Thread-safe handle shared across global hotkeys, Host GUI, signaling control
/// commands from phone clients, and the active screen capture loop.
#[derive(Clone, Default)]
pub struct SharedViewport {
    inner: Arc<Mutex<ViewportState>>,
}

impl SharedViewport {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn snapshot(&self) -> ViewportState {
        self.inner.lock().map(|g| *g).unwrap_or_default()
    }

    /// Step to the next higher zoom level and automatically enable Follow Cursor.
    pub fn zoom_in(&self) -> ViewportState {
        let Ok(mut state) = self.inner.lock() else {
            return ViewportState::default();
        };
        let next = ZOOM_STEPS
            .iter()
            .copied()
            .find(|&z| z > state.zoom + 0.01)
            .unwrap_or(*ZOOM_STEPS.last().unwrap_or(&4.0));
        state.zoom = next;
        state.follow_cursor = true;
        *state
    }

    /// Step to the next lower zoom level (`1.0` returns to full screen).
    pub fn zoom_out(&self) -> ViewportState {
        let Ok(mut state) = self.inner.lock() else {
            return ViewportState::default();
        };
        let next = ZOOM_STEPS
            .iter()
            .rev()
            .copied()
            .find(|&z| z < state.zoom - 0.01)
            .unwrap_or(1.0);
        state.zoom = next;
        if next <= 1.001 {
            state.focus_x = 0.5;
            state.focus_y = 0.5;
        }
        *state
    }

    /// Immediately return to `1.0×` full screen.
    pub fn reset(&self) -> ViewportState {
        let Ok(mut state) = self.inner.lock() else {
            return ViewportState::default();
        };
        state.zoom = 1.0;
        state.focus_x = 0.5;
        state.focus_y = 0.5;
        *state
    }

    /// Explicitly set zoom (`1.0..=4.0`) and follow-cursor state (e.g. from phone client).
    pub fn set(&self, zoom: f32, follow_cursor: bool) -> ViewportState {
        let Ok(mut state) = self.inner.lock() else {
            return ViewportState::default();
        };
        state.zoom = zoom.clamp(1.0, 4.0);
        state.follow_cursor = follow_cursor;
        if state.zoom <= 1.001 {
            state.focus_x = 0.5;
            state.focus_y = 0.5;
        }
        *state
    }

    pub fn toggle_follow(&self) -> ViewportState {
        let Ok(mut state) = self.inner.lock() else {
            return ViewportState::default();
        };
        state.follow_cursor = !state.follow_cursor;
        *state
    }

    /// Map normalized coordinates (`0.0..=1.0`) within the **currently visible
    /// zoomed viewport** back to full-display normalized coordinates (`0.0..=1.0`).
    ///
    /// This guarantees that Direct-Touch taps on a zoomed phone stream land on
    /// the exact pixel the user tapped on the host screen.
    pub fn map_viewport_to_display(&self, norm_x: f32, norm_y: f32) -> (f32, f32) {
        let state = self.snapshot();
        let nx = norm_x.clamp(0.0, 1.0);
        let ny = norm_y.clamp(0.0, 1.0);
        if state.zoom <= 1.001 {
            return (nx, ny);
        }
        let zoom = state.zoom.clamp(1.0, 4.0);
        let frac_w = 1.0 / zoom;
        let frac_h = 1.0 / zoom;
        let origin_x = (state.focus_x - frac_w * 0.5).clamp(0.0, 1.0 - frac_w);
        let origin_y = (state.focus_y - frac_h * 0.5).clamp(0.0, 1.0 - frac_h);
        (
            (origin_x + nx * frac_w).clamp(0.0, 1.0),
            (origin_y + ny * frac_h).clamp(0.0, 1.0),
        )
    }

    /// Scale normalized relative mouse deltas by `1 / zoom` so touchpad swipes
    /// feel 1:1 with the zoomed viewport instead of overshooting.
    pub fn scale_relative_delta(&self, dx: f32, dy: f32) -> (f32, f32) {
        let zoom = self.snapshot().zoom.clamp(1.0, 4.0);
        (dx / zoom, dy / zoom)
    }

    /// Advance smooth follow-cursor tracking for one frame and compute the
    /// clamped crop rectangle in display coordinates (`display_w x display_h`).
    pub fn step_and_crop(
        &self,
        display_w: u32,
        display_h: u32,
        cursor_norm: Option<(f32, f32)>,
    ) -> (f32, CropRect) {
        let dw = display_w.max(2);
        let dh = display_h.max(2);

        let Ok(mut state) = self.inner.lock() else {
            return (1.0, CropRect { x: 0, y: 0, w: dw, h: dh });
        };

        if state.zoom <= 1.001 {
            state.focus_x = 0.5;
            state.focus_y = 0.5;
            return (1.0, CropRect { x: 0, y: 0, w: dw, h: dh });
        }

        if state.follow_cursor {
            if let Some((raw_x, raw_y)) = cursor_norm {
                let cx = raw_x.clamp(0.0, 1.0);
                let cy = raw_y.clamp(0.0, 1.0);
                let dx = cx - state.focus_x;
                let dy = cy - state.focus_y;
                // Tight deadzone eliminates micro-jitter on clicks while keeping
                // follow-cursor tracking snappy and responsive on compact screens.
                const DEADZONE: f32 = 0.012;
                const SMOOTH: f32 = 0.58;
                if dx.abs() > DEADZONE || dy.abs() > DEADZONE {
                    state.focus_x = (state.focus_x + dx * SMOOTH).clamp(0.0, 1.0);
                    state.focus_y = (state.focus_y + dy * SMOOTH).clamp(0.0, 1.0);
                }
            }
        }

        let zoom = state.zoom.clamp(1.0, 4.0);
        let raw_w = ((dw as f32 / zoom).round() as u32).clamp(160.min(dw), dw);
        let raw_h = ((dh as f32 / zoom).round() as u32).clamp(90.min(dh), dh);
        // Keep even dimensions for YUV420/NV12 hardware scalers.
        let crop_w = (raw_w & !1).max(2);
        let crop_h = (raw_h & !1).max(2);
        let max_x = dw.saturating_sub(crop_w);
        let max_y = dh.saturating_sub(crop_h);

        let target_x = (state.focus_x * dw as f32 - crop_w as f32 * 0.5)
            .round()
            .clamp(0.0, max_x as f32) as u32;
        let target_y = (state.focus_y * dh as f32 - crop_h as f32 * 0.5)
            .round()
            .clamp(0.0, max_y as f32) as u32;

        (
            zoom,
            CropRect {
                x: target_x,
                y: target_y,
                w: crop_w,
                h: crop_h,
            },
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn zoom_steps_up_down_and_resets_cleanly() {
        let vp = SharedViewport::new();
        assert_eq!(vp.snapshot().zoom, 1.0);
        assert_eq!(vp.zoom_in().zoom, 1.25);
        assert!(vp.snapshot().follow_cursor);
        assert_eq!(vp.zoom_in().zoom, 1.5);
        assert_eq!(vp.zoom_in().zoom, 2.0);
        assert_eq!(vp.zoom_out().zoom, 1.5);
        assert_eq!(vp.reset().zoom, 1.0);
    }

    #[test]
    fn follow_cursor_tracks_smoothly_and_clamps_to_display_edges() {
        let vp = SharedViewport::new();
        vp.set(2.0, true);

        // Move cursor to top-left corner repeatedly until focus settles
        let mut rect = CropRect { x: 0, y: 0, w: 0, h: 0 };
        for _ in 0..30 {
            let (z, r) = vp.step_and_crop(1920, 1080, Some((0.0, 0.0)));
            assert_eq!(z, 2.0);
            rect = r;
        }
        assert_eq!(rect.w, 960);
        assert_eq!(rect.h, 540);
        assert_eq!(rect.x, 0);
        assert_eq!(rect.y, 0);

        // Move cursor to bottom-right corner
        for _ in 0..30 {
            let (_, r) = vp.step_and_crop(1920, 1080, Some((1.0, 1.0)));
            rect = r;
        }
        assert_eq!(rect.x, 960);
        assert_eq!(rect.y, 540);
        assert_eq!(rect.w % 2, 0);
        assert_eq!(rect.h % 2, 0);
    }

    #[test]
    fn viewport_coordinate_mapping_accounts_for_zoom_and_focus() {
        let vp = SharedViewport::new();
        assert_eq!(vp.map_viewport_to_display(0.25, 0.75), (0.25, 0.75));
        assert_eq!(vp.scale_relative_delta(0.2, -0.1), (0.2, -0.1));

        // 2x zoom clamped at top-left quadrant -> visible display is [0.0..0.5, 0.0..0.5].
        vp.set(2.0, true);
        for _ in 0..30 {
            let _ = vp.step_and_crop(1920, 1080, Some((0.0, 0.0)));
        }
        let (dx, dy) = vp.map_viewport_to_display(0.5, 1.0);
        assert!((dx - 0.25).abs() < 0.01, "expected ~0.25 got {dx}");
        assert!((dy - 0.50).abs() < 0.01, "expected ~0.50 got {dy}");

        let (rdx, rdy) = vp.scale_relative_delta(0.2, -0.1);
        assert!((rdx - 0.1).abs() < 0.001);
        assert!((rdy + 0.05).abs() < 0.001);
    }
}
