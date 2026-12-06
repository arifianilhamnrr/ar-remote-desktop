//! Native Windows remote input injection via Win32 `SendInput` (`user32.dll`).

use crate::hid::hid_to_win_vk;
use crate::{InputError, InputInjector, PermissionStatus};
use ar_protocol::input::{ButtonAction, InputEvent, KeyModifiers, MouseButton, Shortcut};
use std::mem::size_of;

const INPUT_MOUSE: u32 = 0;
const INPUT_KEYBOARD: u32 = 1;

const MOUSEEVENTF_MOVE: u32 = 0x0001;
const MOUSEEVENTF_LEFTDOWN: u32 = 0x0002;
const MOUSEEVENTF_LEFTUP: u32 = 0x0004;
const MOUSEEVENTF_RIGHTDOWN: u32 = 0x0008;
const MOUSEEVENTF_RIGHTUP: u32 = 0x0010;
const MOUSEEVENTF_MIDDLEDOWN: u32 = 0x0020;
const MOUSEEVENTF_MIDDLEUP: u32 = 0x0040;
const MOUSEEVENTF_WHEEL: u32 = 0x0800;
const MOUSEEVENTF_HWHEEL: u32 = 0x1000;
const MOUSEEVENTF_ABSOLUTE: u32 = 0x8000;

const KEYEVENTF_KEYUP: u32 = 0x0002;
const KEYEVENTF_UNICODE: u32 = 0x0004;

const SM_CXSCREEN: i32 = 0;
const SM_CYSCREEN: i32 = 1;

#[repr(C)]
#[derive(Clone, Copy)]
struct MouseInput {
    dx: i32,
    dy: i32,
    mouse_data: u32,
    dw_flags: u32,
    time: u32,
    dw_extra_info: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct KeybdInput {
    w_vk: u16,
    w_scan: u16,
    dw_flags: u32,
    time: u32,
    dw_extra_info: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
union InputUnion {
    mi: MouseInput,
    ki: KeybdInput,
    _pad: [u8; 32],
}

#[repr(C)]
#[derive(Clone, Copy)]
struct WinInput {
    input_type: u32,
    u: InputUnion,
}

#[link(name = "user32")]
extern "system" {
    fn SendInput(c_inputs: u32, p_inputs: *const WinInput, cb_size: i32) -> u32;
    fn GetSystemMetrics(n_index: i32) -> i32;
}

fn send_inputs(inputs: &[WinInput]) -> Result<(), InputError> {
    if inputs.is_empty() {
        return Ok(());
    }
    let sent = unsafe {
        SendInput(
            inputs.len() as u32,
            inputs.as_ptr(),
            size_of::<WinInput>() as i32,
        )
    };
    if sent == 0 {
        return Err(InputError::InjectionFailed("Win32 SendInput failed".into()));
    }
    Ok(())
}

fn mouse_input(dx: i32, dy: i32, mouse_data: u32, dw_flags: u32) -> WinInput {
    WinInput {
        input_type: INPUT_MOUSE,
        u: InputUnion {
            mi: MouseInput {
                dx,
                dy,
                mouse_data,
                dw_flags,
                time: 0,
                dw_extra_info: 0,
            },
        },
    }
}

fn key_input(w_vk: u16, w_scan: u16, dw_flags: u32) -> WinInput {
    WinInput {
        input_type: INPUT_KEYBOARD,
        u: InputUnion {
            ki: KeybdInput {
                w_vk,
                w_scan,
                dw_flags,
                time: 0,
                dw_extra_info: 0,
            },
        },
    }
}

pub struct WindowsInjector {
    left_down: bool,
    right_down: bool,
    middle_down: bool,
}

impl Default for WindowsInjector {
    fn default() -> Self {
        Self::new()
    }
}

impl WindowsInjector {
    pub fn new() -> Self {
        Self {
            left_down: false,
            right_down: false,
            middle_down: false,
        }
    }

    fn tap_combo(mods: &[u16], vk: u16) -> Result<(), InputError> {
        let mut seq = Vec::with_capacity(mods.len() * 2 + 2);
        for &m in mods {
            seq.push(key_input(m, 0, 0));
        }
        seq.push(key_input(vk, 0, 0));
        seq.push(key_input(vk, 0, KEYEVENTF_KEYUP));
        for &m in mods.iter().rev() {
            seq.push(key_input(m, 0, KEYEVENTF_KEYUP));
        }
        send_inputs(&seq)
    }

    fn mods_to_vk(m: KeyModifiers) -> Vec<u16> {
        let mut out = Vec::with_capacity(4);
        if m.ctrl {
            out.push(0xA2); // VK_LCONTROL
        }
        if m.shift {
            out.push(0xA0); // VK_LSHIFT
        }
        if m.alt {
            out.push(0xA4); // VK_LMENU
        }
        if m.meta {
            out.push(0x5B); // VK_LWIN
        }
        out
    }
}

impl InputInjector for WindowsInjector {
    fn inject(&mut self, event: InputEvent) -> Result<(), InputError> {
        match event {
            InputEvent::MouseMoveAbs { x, y } => {
                let ax = (x.clamp(0.0, 1.0) * 65535.0).round() as i32;
                let ay = (y.clamp(0.0, 1.0) * 65535.0).round() as i32;
                send_inputs(&[mouse_input(ax, ay, 0, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE)])
            }
            InputEvent::MouseMoveRel { dx, dy } => {
                let sw = unsafe { GetSystemMetrics(SM_CXSCREEN) }.max(640) as f32;
                let sh = unsafe { GetSystemMetrics(SM_CYSCREEN) }.max(480) as f32;
                let rx = (dx * sw).round() as i32;
                let ry = (dy * sh).round() as i32;
                send_inputs(&[mouse_input(rx, ry, 0, MOUSEEVENTF_MOVE)])
            }
            InputEvent::MouseButton { button, action } => {
                let flag = match (button, action) {
                    (MouseButton::Left, ButtonAction::Down) => {
                        self.left_down = true;
                        MOUSEEVENTF_LEFTDOWN
                    }
                    (MouseButton::Left, ButtonAction::Up) => {
                        self.left_down = false;
                        MOUSEEVENTF_LEFTUP
                    }
                    (MouseButton::Right, ButtonAction::Down) => {
                        self.right_down = true;
                        MOUSEEVENTF_RIGHTDOWN
                    }
                    (MouseButton::Right, ButtonAction::Up) => {
                        self.right_down = false;
                        MOUSEEVENTF_RIGHTUP
                    }
                    (MouseButton::Middle, ButtonAction::Down) => {
                        self.middle_down = true;
                        MOUSEEVENTF_MIDDLEDOWN
                    }
                    (MouseButton::Middle, ButtonAction::Up) => {
                        self.middle_down = false;
                        MOUSEEVENTF_MIDDLEUP
                    }
                };
                send_inputs(&[mouse_input(0, 0, 0, flag)])
            }
            InputEvent::MouseScroll { dx, dy } => {
                let mut seq = Vec::new();
                if dy != 0 {
                    seq.push(mouse_input(0, 0, (dy * 6) as u32, MOUSEEVENTF_WHEEL));
                }
                if dx != 0 {
                    seq.push(mouse_input(0, 0, (dx * 6) as u32, MOUSEEVENTF_HWHEEL));
                }
                send_inputs(&seq)
            }
            InputEvent::Key {
                keycode,
                action,
                modifiers,
            } => {
                let vk = hid_to_win_vk(keycode).ok_or_else(|| {
                    InputError::InjectionFailed(format!("unknown HID keycode {keycode:#x}"))
                })?;
                let mods = Self::mods_to_vk(modifiers);
                let mut seq = Vec::new();
                if action == ButtonAction::Down {
                    for &m in &mods {
                        seq.push(key_input(m, 0, 0));
                    }
                    seq.push(key_input(vk, 0, 0));
                } else {
                    seq.push(key_input(vk, 0, KEYEVENTF_KEYUP));
                    for &m in mods.iter().rev() {
                        seq.push(key_input(m, 0, KEYEVENTF_KEYUP));
                    }
                }
                send_inputs(&seq)
            }
            InputEvent::Text(text) => {
                let mut seq = Vec::with_capacity(text.len() * 2);
                for unit in text.encode_utf16() {
                    if unit == '\n' as u16 {
                        seq.push(key_input(0x0D, 0, 0));
                        seq.push(key_input(0x0D, 0, KEYEVENTF_KEYUP));
                    } else {
                        seq.push(key_input(0, unit, KEYEVENTF_UNICODE));
                        seq.push(key_input(0, unit, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP));
                    }
                }
                send_inputs(&seq)
            }
            InputEvent::Shortcut(shortcut) => {
                const CTRL: u16 = 0xA2;
                const SHIFT: u16 = 0xA0;
                const ALT: u16 = 0xA4;
                const WIN: u16 = 0x5B;
                match shortcut {
                    Shortcut::Escape => Self::tap_combo(&[], 0x1B),
                    Shortcut::Tab => Self::tap_combo(&[], 0x09),
                    Shortcut::AltTab => Self::tap_combo(&[ALT], 0x09),
                    Shortcut::Meta | Shortcut::Spotlight => Self::tap_combo(&[], WIN),
                    Shortcut::Fullscreen => Self::tap_combo(&[], 0x7A), // F11
                    Shortcut::Copy => Self::tap_combo(&[CTRL], 0x43),
                    Shortcut::Paste => Self::tap_combo(&[CTRL], 0x56),
                    Shortcut::Cut => Self::tap_combo(&[CTRL], 0x58),
                    Shortcut::Undo => Self::tap_combo(&[CTRL], 0x5A),
                    Shortcut::Redo => Self::tap_combo(&[CTRL], 0x59),
                    Shortcut::SelectAll => Self::tap_combo(&[CTRL], 0x41),
                    Shortcut::CloseWindow => Self::tap_combo(&[ALT], 0x73), // Alt+F4
                    Shortcut::ShowDesktop => Self::tap_combo(&[WIN], 0x44), // Win+D
                    Shortcut::Enter => Self::tap_combo(&[], 0x0D),
                    Shortcut::Backspace => Self::tap_combo(&[], 0x08),
                    Shortcut::Delete => Self::tap_combo(&[], 0x2E),
                    Shortcut::ArrowUp => Self::tap_combo(&[], 0x26),
                    Shortcut::ArrowDown => Self::tap_combo(&[], 0x28),
                    Shortcut::ArrowLeft => Self::tap_combo(&[], 0x25),
                    Shortcut::ArrowRight => Self::tap_combo(&[], 0x27),
                    Shortcut::PageUp => Self::tap_combo(&[], 0x21),
                    Shortcut::PageDown => Self::tap_combo(&[], 0x22),
                    Shortcut::Home => Self::tap_combo(&[], 0x24),
                    Shortcut::End => Self::tap_combo(&[], 0x23),
                    Shortcut::VolumeUp => Self::tap_combo(&[], 0xAF),
                    Shortcut::VolumeDown => Self::tap_combo(&[], 0xAE),
                    Shortcut::VolumeMute => Self::tap_combo(&[], 0xAD),
                }
            }
        }
    }

    fn release_all(&mut self) {
        let mut seq = Vec::new();
        if self.left_down {
            self.left_down = false;
            seq.push(mouse_input(0, 0, 0, MOUSEEVENTF_LEFTUP));
        }
        if self.right_down {
            self.right_down = false;
            seq.push(mouse_input(0, 0, 0, MOUSEEVENTF_RIGHTUP));
        }
        if self.middle_down {
            self.middle_down = false;
            seq.push(mouse_input(0, 0, 0, MOUSEEVENTF_MIDDLEUP));
        }
        let _ = send_inputs(&seq);
    }

    fn is_available(&self) -> bool {
        true
    }

    fn permissions(&self) -> PermissionStatus {
        PermissionStatus {
            screen_capture: true,
            input_control: true,
        }
    }
}
