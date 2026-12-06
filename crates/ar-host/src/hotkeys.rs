//! Global laptop keyboard shortcuts for Host Viewport Zoom & Follow-Cursor.
//!
//! Shortcuts (works globally even when the Host window is minimized or unfocused):
//! - `Ctrl + =` / `Ctrl + +` / `Ctrl + Numpad+` -> Zoom In (auto-enables Follow Cursor)
//! - `Ctrl + -` / `Ctrl + Numpad-`              -> Zoom Out
//! - `Ctrl + 0` / `Ctrl + Numpad0`              -> Reset to `1.0x` full screen
//! - `Ctrl + Opt/Alt + F`                       -> Toggle Follow Cursor ON/OFF
//!
//! Platform backends:
//! - **macOS:** Carbon `RegisterEventHotKey` (`HIToolbox` / `Carbon.framework`) on the main
//!   AppKit RunLoop — works globally when minimized/backgrounded with **zero extra TCC permissions**
//!   (unlike `CGEventSource::key_state` which macOS blocks for unfocused apps without Input Monitoring).
//! - **Windows:** Win32 `GetAsyncKeyState` polling (works globally across apps & minimized).
//! - **Linux:** In-window `egui` shortcuts + phone remote controls.

use ar_capture::{SharedViewport, ViewportState};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::watch;

static NATIVE_GLOBAL_HOTKEYS_ACTIVE: AtomicBool = AtomicBool::new(false);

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

/// RAII handle keeping system-wide OS hotkeys registered while the Host GUI lives.
pub struct GlobalHotkeyGuard {
    active: bool,
    #[cfg(target_os = "macos")]
    _carbon: Option<macos_carbon::CarbonHotkeys>,
}

impl GlobalHotkeyGuard {
    pub fn is_active(&self) -> bool {
        self.active
    }
}

impl Drop for GlobalHotkeyGuard {
    fn drop(&mut self) {
        if self.active {
            NATIVE_GLOBAL_HOTKEYS_ACTIVE.store(false, Ordering::Release);
        }
    }
}

/// Install OS-native global hotkeys on the GUI main thread so shortcuts work
/// even when the window is minimized to the Dock or behind other apps.
#[must_use]
pub fn install_global_hotkeys(viewport: SharedViewport) -> GlobalHotkeyGuard {
    install_global_hotkeys_with_kill_switch(viewport, None)
}

/// Install OS-native global hotkeys including the emergency Remote Input
/// Kill-Switch (`Ctrl + Shift + Opt + K` on macOS, `F-34`).
#[must_use]
pub fn install_global_hotkeys_with_kill_switch(
    viewport: SharedViewport,
    remote_input_enabled: Option<Arc<AtomicBool>>,
) -> GlobalHotkeyGuard {
    #[cfg(target_os = "macos")]
    {
        match macos_carbon::CarbonHotkeys::install(viewport, remote_input_enabled) {
            Ok(carbon) => {
                NATIVE_GLOBAL_HOTKEYS_ACTIVE.store(true, Ordering::Release);
                println!(
                    "[hotkey] macOS Carbon global hotkeys active ({} bindings — works while minimized)",
                    carbon.registered_count()
                );
                GlobalHotkeyGuard {
                    active: true,
                    _carbon: Some(carbon),
                }
            }
            Err(err) => {
                eprintln!("[hotkey] macOS Carbon hotkey install failed: {err}");
                GlobalHotkeyGuard {
                    active: false,
                    _carbon: None,
                }
            }
        }
    }

    #[cfg(not(target_os = "macos"))]
    {
        let _ = (viewport, remote_input_enabled);
        GlobalHotkeyGuard { active: false }
    }
}

#[cfg(target_os = "macos")]
mod macos_carbon {
    use super::HotkeyAction;
    use ar_capture::SharedViewport;
    use std::ffi::c_void;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex, OnceLock};

    const K_EVENT_CLASS_KEYBOARD: u32 = 0x6b65_7962; // 'keyb'
    const K_EVENT_HOT_KEY_PRESSED: u32 = 5;
    const K_EVENT_PARAM_DIRECT_OBJECT: u32 = 0x2d2d_2d2d; // '----'
    const TYPE_EVENT_HOT_KEY_ID: u32 = 0x686b_6964; // 'hkid'
    const HOTKEY_SIGNATURE: u32 = u32::from_be_bytes(*b"ARHK");

    const CONTROL_KEY: u32 = 0x1000;
    const SHIFT_KEY: u32 = 0x0200;
    const OPTION_KEY: u32 = 0x0800;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct EventTypeSpec {
        event_class: u32,
        event_kind: u32,
    }

    #[repr(C)]
    #[derive(Clone, Copy, Default)]
    struct EventHotKeyID {
        signature: u32,
        id: u32,
    }

    type EventHandlerUPP = unsafe extern "C" fn(
        next_handler: *mut c_void,
        event: *mut c_void,
        user_data: *mut c_void,
    ) -> i32;

    #[link(name = "Carbon", kind = "framework")]
    extern "C" {
        fn GetApplicationEventTarget() -> *mut c_void;
        fn InstallEventHandler(
            in_target: *mut c_void,
            in_handler: EventHandlerUPP,
            in_num_types: usize,
            in_list: *const EventTypeSpec,
            in_user_data: *mut c_void,
            out_ref: *mut *mut c_void,
        ) -> i32;
        fn RemoveEventHandler(in_handler_ref: *mut c_void) -> i32;
        fn RegisterEventHotKey(
            in_hot_key_code: u32,
            in_hot_key_modifiers: u32,
            in_hot_key_id: EventHotKeyID,
            in_target: *mut c_void,
            in_options: u32,
            out_ref: *mut *mut c_void,
        ) -> i32;
        fn UnregisterEventHotKey(in_hot_key: *mut c_void) -> i32;
        fn GetEventParameter(
            in_event: *mut c_void,
            in_name: u32,
            in_desired_type: u32,
            out_actual_type: *mut u32,
            in_buffer_size: usize,
            out_actual_size: *mut usize,
            out_data: *mut c_void,
        ) -> i32;
    }

    static ACTIVE_VIEWPORT: OnceLock<Mutex<Option<SharedViewport>>> = OnceLock::new();
    static ACTIVE_REMOTE_INPUT: OnceLock<Mutex<Option<Arc<AtomicBool>>>> = OnceLock::new();

    fn viewport_slot() -> &'static Mutex<Option<SharedViewport>> {
        ACTIVE_VIEWPORT.get_or_init(|| Mutex::new(None))
    }

    fn remote_input_slot() -> &'static Mutex<Option<Arc<AtomicBool>>> {
        ACTIVE_REMOTE_INPUT.get_or_init(|| Mutex::new(None))
    }

    fn action_for_id(id: u32) -> Option<HotkeyAction> {
        match id {
            1..=3 => Some(HotkeyAction::ZoomIn),
            4..=6 => Some(HotkeyAction::ZoomOut),
            7..=8 => Some(HotkeyAction::Reset),
            9 => Some(HotkeyAction::ToggleFollow),
            _ => None,
        }
    }

    unsafe extern "C" fn carbon_hotkey_callback(
        _next_handler: *mut c_void,
        event: *mut c_void,
        _user_data: *mut c_void,
    ) -> i32 {
        let mut hk_id = EventHotKeyID::default();
        let status = GetEventParameter(
            event,
            K_EVENT_PARAM_DIRECT_OBJECT,
            TYPE_EVENT_HOT_KEY_ID,
            std::ptr::null_mut(),
            std::mem::size_of::<EventHotKeyID>(),
            std::ptr::null_mut(),
            (&mut hk_id as *mut EventHotKeyID).cast::<c_void>(),
        );
        if status == 0 && hk_id.signature == HOTKEY_SIGNATURE {
            if hk_id.id == 10 {
                if let Some(flag) = remote_input_slot().lock().ok().and_then(|g| g.clone()) {
                    let next = !flag.load(Ordering::Acquire);
                    flag.store(next, Ordering::Release);
                    println!(
                        "[hotkey/carbon] Ctrl+Shift+Opt+K -> remote_input={}",
                        if next { "ENABLED" } else { "BLOCKED (KILL-SWITCH)" }
                    );
                }
            } else if let Some(action) = action_for_id(hk_id.id) {
                let maybe_vp = viewport_slot().lock().ok().and_then(|g| g.clone());
                if let Some(vp) = maybe_vp {
                    let next = action.apply(&vp);
                    println!(
                        "[hotkey/carbon] {} -> zoom {:.2}x (follow_cursor={})",
                        action.label(),
                        next.zoom,
                        next.follow_cursor
                    );
                }
            }
        }
        0 // noErr
    }

    pub struct CarbonHotkeys {
        handler_ref: *mut c_void,
        hotkey_refs: Vec<*mut c_void>,
    }

    // Only created and dropped on the GUI main thread (`HostApp` lifetime).
    unsafe impl Send for CarbonHotkeys {}

    impl CarbonHotkeys {
        pub fn install(
            viewport: SharedViewport,
            remote_input_enabled: Option<Arc<AtomicBool>>,
        ) -> Result<Self, String> {
            if let Ok(mut guard) = viewport_slot().lock() {
                *guard = Some(viewport);
            }
            if let Ok(mut guard) = remote_input_slot().lock() {
                *guard = remote_input_enabled;
            }

            let target = unsafe { GetApplicationEventTarget() };
            if target.is_null() {
                return Err("GetApplicationEventTarget returned null".into());
            }

            let spec = EventTypeSpec {
                event_class: K_EVENT_CLASS_KEYBOARD,
                event_kind: K_EVENT_HOT_KEY_PRESSED,
            };
            let mut handler_ref: *mut c_void = std::ptr::null_mut();
            let st = unsafe {
                InstallEventHandler(
                    target,
                    carbon_hotkey_callback,
                    1,
                    &spec,
                    std::ptr::null_mut(),
                    &mut handler_ref,
                )
            };
            if st != 0 || handler_ref.is_null() {
                return Err(format!("InstallEventHandler failed with OSStatus {st}"));
            }

            // (id, macOS virtual keycode, Carbon modifier mask)
            const BINDINGS: &[(u32, u32, u32)] = &[
                (1, 0x18, CONTROL_KEY),               // Ctrl + =
                (2, 0x18, CONTROL_KEY | SHIFT_KEY),   // Ctrl + Shift + = (Ctrl + +)
                (3, 0x45, CONTROL_KEY),               // Ctrl + Numpad +
                (4, 0x1B, CONTROL_KEY),               // Ctrl + -
                (5, 0x1B, CONTROL_KEY | SHIFT_KEY),   // Ctrl + Shift + -
                (6, 0x4E, CONTROL_KEY),               // Ctrl + Numpad -
                (7, 0x1D, CONTROL_KEY),               // Ctrl + 0
                (8, 0x52, CONTROL_KEY),                           // Ctrl + Numpad 0
                (9, 0x03, CONTROL_KEY | OPTION_KEY),              // Ctrl + Opt + F
                (10, 0x28, CONTROL_KEY | SHIFT_KEY | OPTION_KEY), // Ctrl + Shift + Opt + K (Input Kill-Switch)
            ];

            let mut hotkey_refs = Vec::with_capacity(BINDINGS.len());
            for &(id, keycode, mods) in BINDINGS {
                let mut hk_ref: *mut c_void = std::ptr::null_mut();
                let hk_id = EventHotKeyID {
                    signature: HOTKEY_SIGNATURE,
                    id,
                };
                let reg = unsafe {
                    RegisterEventHotKey(keycode, mods, hk_id, target, 0, &mut hk_ref)
                };
                if reg == 0 && !hk_ref.is_null() {
                    hotkey_refs.push(hk_ref);
                } else {
                    eprintln!("[hotkey/carbon] binding id={id} key=0x{keycode:02x} skipped (status={reg})");
                }
            }

            if hotkey_refs.is_empty() {
                unsafe {
                    RemoveEventHandler(handler_ref);
                }
                return Err("no Carbon hotkeys could be registered".into());
            }

            Ok(Self {
                handler_ref,
                hotkey_refs,
            })
        }

        pub fn registered_count(&self) -> usize {
            self.hotkey_refs.len()
        }
    }

    impl Drop for CarbonHotkeys {
        fn drop(&mut self) {
            if let Ok(mut guard) = viewport_slot().lock() {
                *guard = None;
            }
            if let Ok(mut guard) = remote_input_slot().lock() {
                *guard = None;
            }
            for hk in self.hotkey_refs.drain(..) {
                if !hk.is_null() {
                    unsafe {
                        UnregisterEventHotKey(hk);
                    }
                }
            }
            if !self.handler_ref.is_null() {
                unsafe {
                    RemoveEventHandler(self.handler_ref);
                }
                self.handler_ref = std::ptr::null_mut();
            }
        }
    }
}

/// Edge-trigger + gentle repeat gate for polling backends (Windows & macOS CLI fallback).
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
    // When Carbon RegisterEventHotKey is installed on the GUI main thread,
    // skip polling to avoid double-firing while focused.
    if NATIVE_GLOBAL_HOTKEYS_ACTIVE.load(Ordering::Acquire) {
        return None;
    }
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
            return Some(HotkeyAction::ToggleFollow);
        }
        return None;
    }
    if key(0x18) || key(0x45) {
        Some(HotkeyAction::ZoomIn)
    } else if key(0x1B) || key(0x4E) {
        Some(HotkeyAction::ZoomOut)
    } else if key(0x1D) || key(0x52) {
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
            return Some(HotkeyAction::ToggleFollow);
        }
        return None;
    }
    if down(0xBB) || down(0x6B) {
        Some(HotkeyAction::ZoomIn)
    } else if down(0xBD) || down(0x6D) {
        Some(HotkeyAction::ZoomOut)
    } else if down(0x30) || down(0x60) {
        Some(HotkeyAction::Reset)
    } else {
        None
    }
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
fn poll_global_hotkey() -> Option<HotkeyAction> {
    None
}

/// Spawn a lightweight background listener that polls global keyboard shortcuts
/// on Windows (works globally even when minimized) and as a fallback on headless macOS CLI.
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

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_carbon_global_hotkeys_register_without_extra_permissions() {
        let vp = SharedViewport::new();
        let guard = install_global_hotkeys(vp);
        assert!(guard.is_active(), "Carbon RegisterEventHotKey should activate cleanly");
        drop(guard);
        assert!(!NATIVE_GLOBAL_HOTKEYS_ACTIVE.load(Ordering::Acquire));
    }
}
