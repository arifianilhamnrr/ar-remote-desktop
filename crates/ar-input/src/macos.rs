//! Native macOS remote input injection via CoreGraphics (`CGEvent`) and
//! Accessibility TCC checks (`AXIsProcessTrusted`).
//!
//! Features:
//! - Accurate absolute & relative cursor movement clamped to main display bounds
//! - Proper drag event synthesis (`LeftMouseDragged`, `RightMouseDragged`, `OtherMouseDragged`)
//! - Automatic double-click / triple-click state tracking (`kCGMouseEventClickState`)
//! - Smooth 2D pixel scrolling (`CGEventCreateScrollWheelEvent2`)
//! - Full Unicode text injection (`CGEventKeyboardSetUnicodeString`) + HID keycodes
//! - Native macOS shortcut mapping (`Cmd+C/V/X/Z/Shift+Z/A/W/Space/Tab`, `Ctrl+Cmd+F`, etc.)
//! - Safe `release_all()` on disconnect / Kill-Switch so buttons never get stuck

use crate::hid::hid_to_macos_vk;
use crate::{InputError, InputInjector, PermissionStatus};
use ar_protocol::input::{ButtonAction, InputEvent, KeyModifiers, MouseButton, Shortcut};
use std::ffi::c_void;
use std::time::{Duration, Instant};

#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
struct CGPoint {
    x: f64,
    y: f64,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
struct CGSize {
    width: f64,
    height: f64,
}

#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
struct CGRect {
    origin: CGPoint,
    size: CGSize,
}

type CGEventRef = *mut c_void;
type CGEventSourceRef = *mut c_void;
type CFTypeRef = *const c_void;
type CFDictionaryRef = *const c_void;

// Verified against macOS SDK CoreGraphics/CGEventTypes.h & IOLLEvent.h
const K_CG_EVENT_LEFT_MOUSE_DOWN: u32 = 1;
const K_CG_EVENT_LEFT_MOUSE_UP: u32 = 2;
const K_CG_EVENT_RIGHT_MOUSE_DOWN: u32 = 3;
const K_CG_EVENT_RIGHT_MOUSE_UP: u32 = 4;
const K_CG_EVENT_MOUSE_MOVED: u32 = 5;
const K_CG_EVENT_LEFT_MOUSE_DRAGGED: u32 = 6;
const K_CG_EVENT_RIGHT_MOUSE_DRAGGED: u32 = 7;
const K_CG_EVENT_OTHER_MOUSE_DOWN: u32 = 25;
const K_CG_EVENT_OTHER_MOUSE_UP: u32 = 26;
const K_CG_EVENT_OTHER_MOUSE_DRAGGED: u32 = 27;

const K_CG_MOUSE_BUTTON_LEFT: u32 = 0;
const K_CG_MOUSE_BUTTON_RIGHT: u32 = 1;
const K_CG_MOUSE_BUTTON_CENTER: u32 = 2;

const K_CG_SCROLL_EVENT_UNIT_PIXEL: u32 = 0;
const K_CG_HID_EVENT_TAP: u32 = 0;
const K_CG_MOUSE_EVENT_CLICK_STATE: u32 = 1;

const K_CG_FLAG_SHIFT: u64 = 0x0002_0000;
const K_CG_FLAG_CONTROL: u64 = 0x0004_0000;
const K_CG_FLAG_ALTERNATE: u64 = 0x0008_0000;
const K_CG_FLAG_COMMAND: u64 = 0x0010_0000;

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGMainDisplayID() -> u32;
    fn CGDisplayBounds(display: u32) -> CGRect;
    fn CGEventCreate(source: CGEventSourceRef) -> CGEventRef;
    fn CGEventGetLocation(event: CGEventRef) -> CGPoint;
    fn CGEventCreateMouseEvent(
        source: CGEventSourceRef,
        mouse_type: u32,
        mouse_cursor_position: CGPoint,
        mouse_button: u32,
    ) -> CGEventRef;
    fn CGEventCreateKeyboardEvent(
        source: CGEventSourceRef,
        virtual_key: u16,
        key_down: bool,
    ) -> CGEventRef;
    fn CGEventCreateScrollWheelEvent2(
        source: CGEventSourceRef,
        units: u32,
        wheel_count: u32,
        wheel1: i32,
        wheel2: i32,
        wheel3: i32,
    ) -> CGEventRef;
    fn CGEventKeyboardSetUnicodeString(
        event: CGEventRef,
        string_length: usize,
        unicode_string: *const u16,
    );
    fn CGEventSetFlags(event: CGEventRef, flags: u64);
    fn CGEventSetIntegerValueField(event: CGEventRef, field: u32, value: i64);
    fn CGEventPost(tap: u32, event: CGEventRef);
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(cf: CFTypeRef);
    fn CFDictionaryCreate(
        allocator: CFTypeRef,
        keys: *const CFTypeRef,
        values: *const CFTypeRef,
        num_values: isize,
        key_callbacks: *const c_void,
        value_callbacks: *const c_void,
    ) -> CFDictionaryRef;
    static kCFBooleanTrue: CFTypeRef;
    static kCFTypeDictionaryKeyCallBacks: c_void;
    static kCFTypeDictionaryValueCallBacks: c_void;
}

#[link(name = "ApplicationServices", kind = "framework")]
extern "C" {
    fn AXIsProcessTrusted() -> u8;
    fn AXIsProcessTrustedWithOptions(options: CFDictionaryRef) -> u8;
    static kAXTrustedCheckOptionPrompt: CFTypeRef;
}

/// Non-intrusive check whether macOS Accessibility TCC permission is granted.
pub fn accessibility_permission() -> bool {
    unsafe { AXIsProcessTrusted() != 0 }
}

/// Prompt macOS to show the native Accessibility permission dialog (once per
/// process) and return current trust status.
pub fn request_accessibility_permission() -> bool {
    unsafe {
        let keys = [kAXTrustedCheckOptionPrompt];
        let values = [kCFBooleanTrue];
        let dict = CFDictionaryCreate(
            std::ptr::null(),
            keys.as_ptr(),
            values.as_ptr(),
            1,
            &kCFTypeDictionaryKeyCallBacks as *const c_void,
            &kCFTypeDictionaryValueCallBacks as *const c_void,
        );
        let trusted = AXIsProcessTrustedWithOptions(dict) != 0;
        if !dict.is_null() {
            CFRelease(dict);
        }
        trusted
    }
}

fn main_display_bounds() -> CGRect {
    let rect = unsafe { CGDisplayBounds(CGMainDisplayID()) };
    if rect.size.width >= 2.0 && rect.size.height >= 2.0 {
        rect
    } else {
        CGRect {
            origin: CGPoint { x: 0.0, y: 0.0 },
            size: CGSize {
                width: 1920.0,
                height: 1080.0,
            },
        }
    }
}

fn current_cursor_location() -> CGPoint {
    unsafe {
        let ev = CGEventCreate(std::ptr::null_mut());
        if ev.is_null() {
            let b = main_display_bounds();
            return CGPoint {
                x: b.origin.x + b.size.width * 0.5,
                y: b.origin.y + b.size.height * 0.5,
            };
        }
        let loc = CGEventGetLocation(ev);
        CFRelease(ev as CFTypeRef);
        loc
    }
}

fn clamp_point(pt: CGPoint, bounds: CGRect) -> CGPoint {
    let max_x = (bounds.origin.x + bounds.size.width - 1.0).max(bounds.origin.x);
    let max_y = (bounds.origin.y + bounds.size.height - 1.0).max(bounds.origin.y);
    CGPoint {
        x: pt.x.clamp(bounds.origin.x, max_x),
        y: pt.y.clamp(bounds.origin.y, max_y),
    }
}

fn flags_from_modifiers(m: KeyModifiers) -> u64 {
    let mut flags = 0u64;
    if m.shift {
        flags |= K_CG_FLAG_SHIFT;
    }
    if m.ctrl {
        flags |= K_CG_FLAG_CONTROL;
    }
    if m.alt {
        flags |= K_CG_FLAG_ALTERNATE;
    }
    if m.meta {
        flags |= K_CG_FLAG_COMMAND;
    }
    flags
}

pub struct MacosInjector {
    left_down: bool,
    right_down: bool,
    middle_down: bool,
    last_click_at: Option<Instant>,
    last_click_pos: CGPoint,
    last_click_button: Option<MouseButton>,
    click_count: i64,
}

impl Default for MacosInjector {
    fn default() -> Self {
        Self::new()
    }
}

impl MacosInjector {
    pub fn new() -> Self {
        Self {
            left_down: false,
            right_down: false,
            middle_down: false,
            last_click_at: None,
            last_click_pos: CGPoint::default(),
            last_click_button: None,
            click_count: 1,
        }
    }

    fn post_mouse(&self, ev_type: u32, pos: CGPoint, button: u32, click_state: Option<i64>) -> Result<(), InputError> {
        unsafe {
            let ev = CGEventCreateMouseEvent(std::ptr::null_mut(), ev_type, pos, button);
            if ev.is_null() {
                return Err(InputError::InjectionFailed("CGEventCreateMouseEvent returned NULL".into()));
            }
            if let Some(count) = click_state {
                CGEventSetIntegerValueField(ev, K_CG_MOUSE_EVENT_CLICK_STATE, count);
            }
            CGEventPost(K_CG_HID_EVENT_TAP, ev);
            CFRelease(ev as CFTypeRef);
        }
        Ok(())
    }

    fn move_to(&self, pos: CGPoint) -> Result<(), InputError> {
        let (ev_type, btn) = if self.left_down {
            (K_CG_EVENT_LEFT_MOUSE_DRAGGED, K_CG_MOUSE_BUTTON_LEFT)
        } else if self.right_down {
            (K_CG_EVENT_RIGHT_MOUSE_DRAGGED, K_CG_MOUSE_BUTTON_RIGHT)
        } else if self.middle_down {
            (K_CG_EVENT_OTHER_MOUSE_DRAGGED, K_CG_MOUSE_BUTTON_CENTER)
        } else {
            (K_CG_EVENT_MOUSE_MOVED, K_CG_MOUSE_BUTTON_LEFT)
        };
        self.post_mouse(ev_type, pos, btn, None)
    }

    fn post_key(&self, vk: u16, down: bool, flags: u64) -> Result<(), InputError> {
        unsafe {
            let ev = CGEventCreateKeyboardEvent(std::ptr::null_mut(), vk, down);
            if ev.is_null() {
                return Err(InputError::InjectionFailed("CGEventCreateKeyboardEvent returned NULL".into()));
            }
            if flags != 0 {
                CGEventSetFlags(ev, flags);
            }
            CGEventPost(K_CG_HID_EVENT_TAP, ev);
            CFRelease(ev as CFTypeRef);
        }
        Ok(())
    }

    fn tap_key(&self, vk: u16, flags: u64) -> Result<(), InputError> {
        self.post_key(vk, true, flags)?;
        self.post_key(vk, false, flags)
    }

    fn post_unicode_text(&self, text: &str) -> Result<(), InputError> {
        if text.is_empty() {
            return Ok(());
        }
        // Handle newline/tab/backspace as real keystrokes so terminals & editors behave naturally.
        let mut buf: Vec<u16> = Vec::with_capacity(20);
        let flush = |chunk: &mut Vec<u16>| -> Result<(), InputError> {
            if chunk.is_empty() {
                return Ok(());
            }
            unsafe {
                let down = CGEventCreateKeyboardEvent(std::ptr::null_mut(), 0, true);
                if down.is_null() {
                    return Err(InputError::InjectionFailed("unicode keyDown NULL".into()));
                }
                CGEventKeyboardSetUnicodeString(down, chunk.len(), chunk.as_ptr());
                CGEventPost(K_CG_HID_EVENT_TAP, down);
                CFRelease(down as CFTypeRef);

                let up = CGEventCreateKeyboardEvent(std::ptr::null_mut(), 0, false);
                if !up.is_null() {
                    CGEventKeyboardSetUnicodeString(up, chunk.len(), chunk.as_ptr());
                    CGEventPost(K_CG_HID_EVENT_TAP, up);
                    CFRelease(up as CFTypeRef);
                }
            }
            chunk.clear();
            Ok(())
        };

        for ch in text.chars() {
            match ch {
                '\n' | '\r' => {
                    flush(&mut buf)?;
                    self.tap_key(0x24, 0)?; // Return
                }
                '\t' => {
                    flush(&mut buf)?;
                    self.tap_key(0x30, 0)?; // Tab
                }
                '\u{0008}' => {
                    flush(&mut buf)?;
                    self.tap_key(0x33, 0)?; // Backspace
                }
                _ => {
                    let mut enc = [0u16; 2];
                    let units = ch.encode_utf16(&mut enc);
                    if buf.len() + units.len() > 20 {
                        flush(&mut buf)?;
                    }
                    buf.extend_from_slice(units);
                }
            }
        }
        flush(&mut buf)
    }

    fn inject_shortcut(&self, shortcut: Shortcut) -> Result<(), InputError> {
        let (vk, flags) = match shortcut {
            Shortcut::Escape => (0x35, 0),
            Shortcut::Tab => (0x30, 0),
            Shortcut::AltTab => (0x30, K_CG_FLAG_COMMAND), // Cmd+Tab app switcher
            Shortcut::Meta => (0x31, K_CG_FLAG_COMMAND),   // Cmd+Space Spotlight
            Shortcut::Spotlight => (0x31, K_CG_FLAG_COMMAND),
            Shortcut::Fullscreen => (0x03, K_CG_FLAG_CONTROL | K_CG_FLAG_COMMAND), // Ctrl+Cmd+F
            Shortcut::Copy => (0x08, K_CG_FLAG_COMMAND),      // Cmd+C
            Shortcut::Paste => (0x09, K_CG_FLAG_COMMAND),     // Cmd+V
            Shortcut::Cut => (0x07, K_CG_FLAG_COMMAND),       // Cmd+X
            Shortcut::Undo => (0x06, K_CG_FLAG_COMMAND),      // Cmd+Z
            Shortcut::Redo => (0x06, K_CG_FLAG_COMMAND | K_CG_FLAG_SHIFT), // Cmd+Shift+Z
            Shortcut::SelectAll => (0x00, K_CG_FLAG_COMMAND), // Cmd+A
            Shortcut::CloseWindow => (0x0D, K_CG_FLAG_COMMAND), // Cmd+W
            Shortcut::ShowDesktop => (0x67, 0),               // F11
            Shortcut::Enter => (0x24, 0),
            Shortcut::Backspace => (0x33, 0),
            Shortcut::Delete => (0x75, 0),
            Shortcut::ArrowUp => (0x7E, 0),
            Shortcut::ArrowDown => (0x7D, 0),
            Shortcut::ArrowLeft => (0x7B, 0),
            Shortcut::ArrowRight => (0x7C, 0),
            Shortcut::PageUp => (0x74, 0),
            Shortcut::PageDown => (0x79, 0),
            Shortcut::Home => (0x73, 0),
            Shortcut::End => (0x77, 0),
            Shortcut::VolumeUp => (0x48, 0),
            Shortcut::VolumeDown => (0x49, 0),
            Shortcut::VolumeMute => (0x4A, 0),
        };
        self.tap_key(vk, flags)
    }
}

impl InputInjector for MacosInjector {
    fn inject(&mut self, event: InputEvent) -> Result<(), InputError> {
        if !accessibility_permission() {
            return Err(InputError::PermissionDenied(
                "Aktifkan AR Remote Desktop Host di System Settings -> Privacy & Security -> Accessibility".into(),
            ));
        }

        match event {
            InputEvent::MouseMoveAbs { x, y } => {
                let bounds = main_display_bounds();
                let target = clamp_point(
                    CGPoint {
                        x: bounds.origin.x + f64::from(x.clamp(0.0, 1.0)) * bounds.size.width,
                        y: bounds.origin.y + f64::from(y.clamp(0.0, 1.0)) * bounds.size.height,
                    },
                    bounds,
                );
                self.move_to(target)
            }
            InputEvent::MouseMoveRel { dx, dy } => {
                let bounds = main_display_bounds();
                let cur = current_cursor_location();
                let target = clamp_point(
                    CGPoint {
                        x: cur.x + f64::from(dx) * bounds.size.width,
                        y: cur.y + f64::from(dy) * bounds.size.height,
                    },
                    bounds,
                );
                self.move_to(target)
            }
            InputEvent::MouseButton { button, action } => {
                let pos = current_cursor_location();
                let now = Instant::now();
                if action == ButtonAction::Down {
                    let is_consecutive = self
                        .last_click_at
                        .map(|t| now.duration_since(t) <= Duration::from_millis(450))
                        .unwrap_or(false)
                        && self.last_click_button == Some(button)
                        && (pos.x - self.last_click_pos.x).hypot(pos.y - self.last_click_pos.y) <= 8.0;
                    self.click_count = if is_consecutive {
                        (self.click_count + 1).min(3)
                    } else {
                        1
                    };
                    self.last_click_at = Some(now);
                    self.last_click_pos = pos;
                    self.last_click_button = Some(button);
                }

                let (ev_type, cg_btn) = match (button, action) {
                    (MouseButton::Left, ButtonAction::Down) => {
                        self.left_down = true;
                        (K_CG_EVENT_LEFT_MOUSE_DOWN, K_CG_MOUSE_BUTTON_LEFT)
                    }
                    (MouseButton::Left, ButtonAction::Up) => {
                        self.left_down = false;
                        (K_CG_EVENT_LEFT_MOUSE_UP, K_CG_MOUSE_BUTTON_LEFT)
                    }
                    (MouseButton::Right, ButtonAction::Down) => {
                        self.right_down = true;
                        (K_CG_EVENT_RIGHT_MOUSE_DOWN, K_CG_MOUSE_BUTTON_RIGHT)
                    }
                    (MouseButton::Right, ButtonAction::Up) => {
                        self.right_down = false;
                        (K_CG_EVENT_RIGHT_MOUSE_UP, K_CG_MOUSE_BUTTON_RIGHT)
                    }
                    (MouseButton::Middle, ButtonAction::Down) => {
                        self.middle_down = true;
                        (K_CG_EVENT_OTHER_MOUSE_DOWN, K_CG_MOUSE_BUTTON_CENTER)
                    }
                    (MouseButton::Middle, ButtonAction::Up) => {
                        self.middle_down = false;
                        (K_CG_EVENT_OTHER_MOUSE_UP, K_CG_MOUSE_BUTTON_CENTER)
                    }
                };
                self.post_mouse(ev_type, pos, cg_btn, Some(self.click_count))
            }
            InputEvent::MouseScroll { dx, dy } => {
                unsafe {
                    let ev = CGEventCreateScrollWheelEvent2(
                        std::ptr::null_mut(),
                        K_CG_SCROLL_EVENT_UNIT_PIXEL,
                        2,
                        dy,
                        dx,
                        0,
                    );
                    if ev.is_null() {
                        return Err(InputError::InjectionFailed("scroll wheel event NULL".into()));
                    }
                    CGEventPost(K_CG_HID_EVENT_TAP, ev);
                    CFRelease(ev as CFTypeRef);
                }
                Ok(())
            }
            InputEvent::Key {
                keycode,
                action,
                modifiers,
            } => {
                let vk = hid_to_macos_vk(keycode).ok_or_else(|| {
                    InputError::InjectionFailed(format!("unknown HID keycode {keycode:#x}"))
                })?;
                let flags = flags_from_modifiers(modifiers);
                self.post_key(vk, action == ButtonAction::Down, flags)
            }
            InputEvent::Text(text) => self.post_unicode_text(&text),
            InputEvent::Shortcut(shortcut) => self.inject_shortcut(shortcut),
        }
    }

    fn release_all(&mut self) {
        if !accessibility_permission() {
            self.left_down = false;
            self.right_down = false;
            self.middle_down = false;
            return;
        }
        let pos = current_cursor_location();
        if self.left_down {
            self.left_down = false;
            let _ = self.post_mouse(K_CG_EVENT_LEFT_MOUSE_UP, pos, K_CG_MOUSE_BUTTON_LEFT, Some(1));
        }
        if self.right_down {
            self.right_down = false;
            let _ = self.post_mouse(K_CG_EVENT_RIGHT_MOUSE_UP, pos, K_CG_MOUSE_BUTTON_RIGHT, Some(1));
        }
        if self.middle_down {
            self.middle_down = false;
            let _ = self.post_mouse(K_CG_EVENT_OTHER_MOUSE_UP, pos, K_CG_MOUSE_BUTTON_CENTER, Some(1));
        }
    }

    fn is_available(&self) -> bool {
        accessibility_permission()
    }

    fn permissions(&self) -> PermissionStatus {
        PermissionStatus {
            screen_capture: true,
            input_control: accessibility_permission(),
        }
    }
}
