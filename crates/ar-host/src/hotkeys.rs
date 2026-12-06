//! Global laptop keyboard shortcuts for Host Viewport Zoom & Follow-Cursor.
//!
//! Shortcuts (works across apps on macOS & Windows without conflicting with macOS `Cmd +`/`Cmd -`):
//! - `Ctrl + =` / `Ctrl + +` / `Ctrl + Numpad+` -> Zoom In (auto-enables Follow Cursor)
//! - `Ctrl + -` / `Ctrl + Numpad-`              -> Zoom Out
//! - `Ctrl + 0` / `Ctrl + Numpad0`              -> Reset to `1.0x` full screen
//! - `Ctrl + Opt/Alt + F`                       -> Toggle Follow Cursor ON/OFF

use ar_capture::{SharedViewport, ViewportState};
use std::time::{Duration, Instant};
use tokio::sync::watch;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HotkeyAction {
    ZoomIn,
    ZoomOut,
    Reset,
    ToggleFollow,
}

impl HotkeyAction {
    pub fn apply(self, viewport: &SharedViewport) -> ViewportState {
        match self {
            HotkeyAction::ZoomIn => viewport.zoom_in(),
            HotkeyAction::ZoomOut => viewport.zoom_out(),
            HotkeyAction::Reset => viewport.reset(),
            HotkeyAction::ToggleFollow => viewport.toggle_follow(),
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            HotkeyAction::ZoomIn => "Ctrl +",
            HotkeyAction::ZoomOut => "Ctrl -",
            HotkeyAction::Reset => "Ctrl 0",
            HotkeyAction::ToggleFollow => "Ctrl+Alt+F",
        }
    }
}

/// Edge-trigger + gentle repeat gate so a single keypress steps zoom once
/// while holding the key steps cleanly every ~260ms.
#[derive(Debug, Default)]
struct HotkeyDebouncer {
    active: Option<HotkeyAction>,
    last_fired: Option<Instant>,
}

impl HotkeyDebouncer {
    const REPEAT_DELAY: Duration = Duration::from_millis(260);

    fn poll(&mut self, current: Option<HotkeyAction>, now: Instant) -> Option<HotkeyAction> {
        let Some(action) = current else {
            self.active = None;
            return None;
        };
        let should_fire = match (self.active, self.last_fired) {
            (Some(prev), Some(last)) if prev == action => {
                now.saturating_duration_since(last) >= Self::REPEAT_DELAY
            }
            _ => true,
        };
        if should_fire {
            self.active = Some(action);
            self.last_fired = Some(now);
            Some(action)
        } else {
            None
        }
    }
}

#[cfg(target_os = "macos")]
fn poll_global_hotkey() -> Option<HotkeyAction> {
    use objc2_core_graphics::{CGEventSource, CGEventSourceStateID};

    let key = |code: u16| CGEventSource::key_state(CGEventSourceStateID::CombinedSessionState, code);
    let ctrl = key(0x3B) || key(0x3E); // Left/Right Control
    let cmd = key(0x37) || key(0x36); // Left/Right Command
    if !ctrl || cmd {
        return None;
    }
    let opt = key(0x3A) || key(0x3D); // Left/Right Option
    if opt {
        if key(0x03) {
            // 'F'
            return Some(HotkeyAction::ToggleFollow);
        }
        return None;
    }
    if key(0x18) || key(0x45) {
        // '=' / '+' (works with or without Shift) or Numpad '+'
        Some(HotkeyAction::ZoomIn)
    } else if key(0x1B) || key(0x4E) {
        // '-' or Numpad '-'
        Some(HotkeyAction::ZoomOut)
    } else if key(0x1D) || key(0x52) {
        // '0' or Numpad '0'
        Some(HotkeyAction::Reset)
    } else {
        None
    }
}

#[cfg(target_os = "windows")]
fn poll_global_hotkey() -> Option<HotkeyAction> {
    extern "system" {
        fn GetAsyncKeyState(v_key: i32) -> i16;
    }
    let down = |vk: i32| ((unsafe { GetAsyncKeyState(vk) }) as u16 & 0x8000) != 0;

    let ctrl = down(0x11); // VK_CONTROL
    let win = down(0x5B) || down(0x5C); // VK_LWIN / VK_RWIN
    if !ctrl || win {
        return None;
    }
    let alt = down(0x12); // VK_MENU
    if alt {
        if down(0x46) {
            // 'F'
            return Some(HotkeyAction::ToggleFollow);
        }
        return None;
    }
    if down(0xBB) || down(0x6B) {
        // VK_OEM_PLUS ('=' / '+') or VK_ADD (Numpad '+')
        Some(HotkeyAction::ZoomIn)
    } else if down(0xBD) || down(0x6D) {
        // VK_OEM_MINUS ('-') or VK_SUBTRACT (Numpad '-')
        Some(HotkeyAction::ZoomOut)
    } else if down(0x30) || down(0x60) {
        // '0' or VK_NUMPAD0
        Some(HotkeyAction::Reset)
    } else {
        None
    }
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
fn poll_global_hotkey() -> Option<HotkeyAction> {
    // Wayland compositors isolate global keyboard state by design;
    // Linux users control zoom via Host GUI shortcuts (`ar-host-ui`) or phone client.
    None
}

/// Spawn a lightweight background listener that polls global keyboard shortcuts
/// at ~40 Hz and updates the shared viewport immediately.
pub fn spawn_hotkey_listener(
    viewport: SharedViewport,
    mut shutdown_rx: watch::Receiver<bool>,
) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        let mut tick = tokio::time::interval(Duration::from_millis(25));
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let mut debouncer = HotkeyDebouncer::default();
        loop {
            tokio::select! {
                _ = shutdown_rx.changed() => {
                    if *shutdown_rx.borrow() {
                        break;
                    }
                }
                _ = tick.tick() => {
                    if let Some(action) = debouncer.poll(poll_global_hotkey(), Instant::now()) {
                        let next = action.apply(&viewport);
                        println!(
                            "[hotkey] {} -> zoom {:.2}x (follow_cursor={})",
                            action.label(),
                            next.zoom,
                            next.follow_cursor
                        );
                    }
                }
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn debouncer_triggers_on_edge_and_throttles_hold() {
        let mut d = HotkeyDebouncer::default();
        let t0 = Instant::now();
        assert_eq!(d.poll(Some(HotkeyAction::ZoomIn), t0), Some(HotkeyAction::ZoomIn));
        assert_eq!(
            d.poll(Some(HotkeyAction::ZoomIn), t0 + Duration::from_millis(80)),
            None
        );
        assert_eq!(
            d.poll(Some(HotkeyAction::ZoomIn), t0 + Duration::from_millis(300)),
            Some(HotkeyAction::ZoomIn)
        );
        // Releasing resets immediately for next tap
        assert_eq!(d.poll(None, t0 + Duration::from_millis(320)), None);
        assert_eq!(
            d.poll(Some(HotkeyAction::ZoomIn), t0 + Duration::from_millis(340)),
            Some(HotkeyAction::ZoomIn)
        );
    }

    #[test]
    fn hotkey_actions_update_shared_viewport() {
        let vp = SharedViewport::new();
        assert_eq!(HotkeyAction::ZoomIn.apply(&vp).zoom, 1.25);
        assert!(vp.snapshot().follow_cursor);
        assert_eq!(HotkeyAction::ToggleFollow.apply(&vp).follow_cursor, false);
        assert_eq!(HotkeyAction::ZoomIn.apply(&vp).follow_cursor, true);
        assert_eq!(HotkeyAction::Reset.apply(&vp).zoom, 1.0);
    }
}
