//! Linux remote input injection for CachyOS / Hyprland (Wayland) and X11.
//!
//! Primary path: pure-Rust `/dev/uinput` virtual mouse + keyboard device
//! (zero C dependencies, works natively on Hyprland, Sway, GNOME, KDE, and X11).
//! Fallback path: if `/dev/uinput` is not writable yet, falls back to CLI
//! injectors (`ydotool` / `wtype` / `xdotool`) if installed.

use crate::hid::hid_to_linux_evdev;
use crate::{InputError, InputInjector, PermissionStatus};
use ar_protocol::input::{ButtonAction, InputEvent, KeyModifiers, MouseButton, Shortcut};
use std::fs::{File, OpenOptions};
use std::io::Write;
use std::os::fd::AsRawFd;
use std::process::Command;

const EV_SYN: u16 = 0x00;
const EV_KEY: u16 = 0x01;
const EV_REL: u16 = 0x02;
const EV_ABS: u16 = 0x03;

const SYN_REPORT: u16 = 0;

const REL_X: u16 = 0x00;
const REL_Y: u16 = 0x01;
const REL_HWHEEL: u16 = 0x06;
const REL_WHEEL: u16 = 0x08;

const ABS_X: u16 = 0x00;
const ABS_Y: u16 = 0x01;
const ABS_MAX: i32 = 32767;

const BTN_LEFT: u16 = 0x110;
const BTN_RIGHT: u16 = 0x111;
const BTN_MIDDLE: u16 = 0x112;

// Linux uinput ioctl request codes (x86_64 / aarch64)
const UI_DEV_CREATE: u64 = 0x5501;
const UI_DEV_DESTROY: u64 = 0x5502;
const UI_SET_EVBIT: u64 = 0x4004_5564;
const UI_SET_KEYBIT: u64 = 0x4004_5565;
const UI_SET_RELBIT: u64 = 0x4004_5566;
const UI_SET_ABSBIT: u64 = 0x4004_5567;
const UI_ABS_SETUP: u64 = 0x401C_5504;
const UI_DEV_SETUP: u64 = 0x405C_5503;

const BUS_VIRTUAL: u16 = 0x06;

#[repr(C)]
struct InputId {
    bustype: u16,
    vendor: u16,
    product: u16,
    version: u16,
}

#[repr(C)]
struct UinputSetup {
    id: InputId,
    name: [u8; 80],
    ff_effects_max: u32,
}

#[repr(C)]
struct InputAbsinfo {
    value: i32,
    minimum: i32,
    maximum: i32,
    fuzz: i32,
    flat: i32,
    resolution: i32,
}

#[repr(C)]
struct UinputAbsSetup {
    code: u16,
    _pad: u16,
    absinfo: InputAbsinfo,
}

#[repr(C)]
struct InputEventRaw {
    tv_sec: i64,
    tv_usec: i64,
    type_: u16,
    code: u16,
    value: i32,
}

extern "C" {
    fn ioctl(fd: i32, request: u64, ...) -> i32;
}

pub fn linux_input_permission() -> bool {
    OpenOptions::new().write(true).open("/dev/uinput").is_ok()
        || Command::new("which")
            .arg("ydotool")
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false)
        || Command::new("which")
            .arg("xdotool")
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false)
}

struct UinputDevice {
    file: File,
}

impl UinputDevice {
    fn open() -> Result<Self, InputError> {
        let file = OpenOptions::new()
            .write(true)
            .open("/dev/uinput")
            .map_err(|e| {
                InputError::PermissionDenied(format!(
                    "/dev/uinput tidak dapat ditulis ({e}). Jalankan: sudo usermod -aG input $USER atau pasang udev rule uinput."
                ))
            })?;
        let fd = file.as_raw_fd();
        unsafe {
            ioctl(fd, UI_SET_EVBIT, EV_SYN as i32);
            ioctl(fd, UI_SET_EVBIT, EV_KEY as i32);
            ioctl(fd, UI_SET_EVBIT, EV_REL as i32);
            ioctl(fd, UI_SET_EVBIT, EV_ABS as i32);

            for rel in [REL_X, REL_Y, REL_WHEEL, REL_HWHEEL] {
                ioctl(fd, UI_SET_RELBIT, rel as i32);
            }
            for abs in [ABS_X, ABS_Y] {
                ioctl(fd, UI_SET_ABSBIT, abs as i32);
                let abs_setup = UinputAbsSetup {
                    code: abs,
                    _pad: 0,
                    absinfo: InputAbsinfo {
                        value: 0,
                        minimum: 0,
                        maximum: ABS_MAX,
                        fuzz: 0,
                        flat: 0,
                        resolution: 1,
                    },
                };
                ioctl(fd, UI_ABS_SETUP, &abs_setup as *const UinputAbsSetup);
            }
            for btn in [BTN_LEFT, BTN_RIGHT, BTN_MIDDLE] {
                ioctl(fd, UI_SET_KEYBIT, btn as i32);
            }
            for code in 1u16..=127u16 {
                ioctl(fd, UI_SET_KEYBIT, code as i32);
            }

            let mut name = [0u8; 80];
            let label = b"AR Remote Desktop Virtual Input";
            name[..label.len()].copy_from_slice(label);
            let setup = UinputSetup {
                id: InputId {
                    bustype: BUS_VIRTUAL,
                    vendor: 0x4152,
                    product: 0x0002,
                    version: 1,
                },
                name,
                ff_effects_max: 0,
            };
            if ioctl(fd, UI_DEV_SETUP, &setup as *const UinputSetup) < 0 {
                return Err(InputError::InjectionFailed("UI_DEV_SETUP failed".into()));
            }
            if ioctl(fd, UI_DEV_CREATE) < 0 {
                return Err(InputError::InjectionFailed("UI_DEV_CREATE failed".into()));
            }
        }
        Ok(Self { file })
    }

    fn emit(&mut self, type_: u16, code: u16, value: i32) -> Result<(), InputError> {
        let ev = InputEventRaw {
            tv_sec: 0,
            tv_usec: 0,
            type_,
            code,
            value,
        };
        let bytes = unsafe {
            std::slice::from_raw_parts(
                (&ev as *const InputEventRaw) as *const u8,
                std::mem::size_of::<InputEventRaw>(),
            )
        };
        self.file
            .write_all(bytes)
            .map_err(|e| InputError::InjectionFailed(format!("uinput write: {e}")))
    }

    fn syn(&mut self) -> Result<(), InputError> {
        self.emit(EV_SYN, SYN_REPORT, 0)
    }

    fn tap_combo(&mut self, mods: &[u16], key: u16) -> Result<(), InputError> {
        for &m in mods {
            self.emit(EV_KEY, m, 1)?;
        }
        self.emit(EV_KEY, key, 1)?;
        self.syn()?;
        self.emit(EV_KEY, key, 0)?;
        for &m in mods.iter().rev() {
            self.emit(EV_KEY, m, 0)?;
        }
        self.syn()
    }
}

impl Drop for UinputDevice {
    fn drop(&mut self) {
        unsafe {
            ioctl(self.file.as_raw_fd(), UI_DEV_DESTROY);
        }
    }
}

pub struct LinuxInjector {
    uinput: Option<UinputDevice>,
    left_down: bool,
    right_down: bool,
    middle_down: bool,
}

impl Default for LinuxInjector {
    fn default() -> Self {
        Self::new()
    }
}

impl LinuxInjector {
    pub fn new() -> Self {
        Self {
            uinput: UinputDevice::open().ok(),
            left_down: false,
            right_down: false,
            middle_down: false,
        }
    }

    fn ensure_uinput(&mut self) -> Option<&mut UinputDevice> {
        if self.uinput.is_none() {
            self.uinput = UinputDevice::open().ok();
        }
        self.uinput.as_mut()
    }

    fn ascii_to_evdev(ch: char) -> Option<(u16, bool)> {
        let (code, shift) = match ch {
            'a'..='z' => (hid_to_linux_evdev(0x04 + (ch as u16 - 'a' as u16))?, false),
            'A'..='Z' => (hid_to_linux_evdev(0x04 + (ch as u16 - 'A' as u16))?, true),
            '1'..='9' => (2 + (ch as u16 - '1' as u16), false),
            '0' => (11, false),
            ' ' => (57, false),
            '\n' | '\r' => (28, false),
            '\t' => (15, false),
            '-' => (12, false),
            '_' => (12, true),
            '=' => (13, false),
            '+' => (13, true),
            '[' => (26, false),
            '{' => (26, true),
            ']' => (27, false),
            '}' => (27, true),
            '\\' => (43, false),
            '|' => (43, true),
            ';' => (39, false),
            ':' => (39, true),
            '\'' => (40, false),
            '"' => (40, true),
            '`' => (41, false),
            '~' => (41, true),
            ',' => (51, false),
            '<' => (51, true),
            '.' => (52, false),
            '>' => (52, true),
            '/' => (53, false),
            '?' => (53, true),
            '!' => (2, true),
            '@' => (3, true),
            '#' => (4, true),
            '$' => (5, true),
            '%' => (6, true),
            '^' => (7, true),
            '&' => (8, true),
            '*' => (9, true),
            '(' => (10, true),
            ')' => (11, true),
            _ => return None,
        };
        Some((code, shift))
    }

    fn mods_to_evdev(m: KeyModifiers) -> Vec<u16> {
        let mut out = Vec::with_capacity(4);
        if m.ctrl {
            out.push(29); // KEY_LEFTCTRL
        }
        if m.shift {
            out.push(42); // KEY_LEFTSHIFT
        }
        if m.alt {
            out.push(56); // KEY_LEFTALT
        }
        if m.meta {
            out.push(125); // KEY_LEFTMETA
        }
        out
    }

    fn fallback_text(text: &str) -> Result<(), InputError> {
        if Command::new("wtype").arg(text).status().map(|s| s.success()).unwrap_or(false) {
            return Ok(());
        }
        if Command::new("xdotool")
            .args(["type", "--clearmodifiers", "--", text])
            .status()
            .map(|s| s.success())
            .unwrap_or(false)
        {
            return Ok(());
        }
        Err(InputError::PermissionDenied(
            "Butuh akses /dev/uinput (atau install wtype/ydotool/xdotool) untuk input remote di Linux".into(),
        ))
    }
}

impl InputInjector for LinuxInjector {
    fn inject(&mut self, event: InputEvent) -> Result<(), InputError> {
        let Some(dev) = self.ensure_uinput() else {
            return match event {
                InputEvent::Text(t) => Self::fallback_text(&t),
                _ => Err(InputError::PermissionDenied(
                    "Tambahkan user ke grup `input` / udev rule `/dev/uinput` untuk remote mouse & keyboard di Hyprland/Linux.".into(),
                )),
            };
        };

        match event {
            InputEvent::MouseMoveAbs { x, y } => {
                let ax = (x.clamp(0.0, 1.0) * ABS_MAX as f32).round() as i32;
                let ay = (y.clamp(0.0, 1.0) * ABS_MAX as f32).round() as i32;
                dev.emit(EV_ABS, ABS_X, ax)?;
                dev.emit(EV_ABS, ABS_Y, ay)?;
                dev.syn()
            }
            InputEvent::MouseMoveRel { dx, dy } => {
                // Scale normalized delta against a nominal 1920x1080 surface.
                let rx = (dx * 1920.0).round() as i32;
                let ry = (dy * 1080.0).round() as i32;
                if rx != 0 {
                    dev.emit(EV_REL, REL_X, rx)?;
                }
                if ry != 0 {
                    dev.emit(EV_REL, REL_Y, ry)?;
                }
                dev.syn()
            }
            InputEvent::MouseButton { button, action } => {
                let down = action == ButtonAction::Down;
                let code = match button {
                    MouseButton::Left => {
                        self.left_down = down;
                        BTN_LEFT
                    }
                    MouseButton::Right => {
                        self.right_down = down;
                        BTN_RIGHT
                    }
                    MouseButton::Middle => {
                        self.middle_down = down;
                        BTN_MIDDLE
                    }
                };
                dev.emit(EV_KEY, code, i32::from(down))?;
                dev.syn()
            }
            InputEvent::MouseScroll { dx, dy } => {
                let steps_y = (dy / 16).clamp(-12, 12);
                let steps_x = (dx / 16).clamp(-12, 12);
                let sy = if steps_y == 0 && dy != 0 { dy.signum() } else { steps_y };
                let sx = if steps_x == 0 && dx != 0 { dx.signum() } else { steps_x };
                if sy != 0 {
                    dev.emit(EV_REL, REL_WHEEL, sy)?;
                }
                if sx != 0 {
                    dev.emit(EV_REL, REL_HWHEEL, sx)?;
                }
                dev.syn()
            }
            InputEvent::Key {
                keycode,
                action,
                modifiers,
            } => {
                let code = hid_to_linux_evdev(keycode).ok_or_else(|| {
                    InputError::InjectionFailed(format!("unknown HID keycode {keycode:#x}"))
                })?;
                let mods = Self::mods_to_evdev(modifiers);
                if action == ButtonAction::Down {
                    for &m in &mods {
                        dev.emit(EV_KEY, m, 1)?;
                    }
                    dev.emit(EV_KEY, code, 1)?;
                    dev.syn()
                } else {
                    dev.emit(EV_KEY, code, 0)?;
                    for &m in mods.iter().rev() {
                        dev.emit(EV_KEY, m, 0)?;
                    }
                    dev.syn()
                }
            }
            InputEvent::Text(text) => {
                for ch in text.chars() {
                    if let Some((code, shift)) = Self::ascii_to_evdev(ch) {
                        if shift {
                            dev.tap_combo(&[42], code)?;
                        } else {
                            dev.tap_combo(&[], code)?;
                        }
                    }
                }
                Ok(())
            }
            InputEvent::Shortcut(shortcut) => {
                const CTRL: u16 = 29;
                const SHIFT: u16 = 42;
                const ALT: u16 = 56;
                const SUPER: u16 = 125;
                match shortcut {
                    Shortcut::Escape => dev.tap_combo(&[], 1),
                    Shortcut::Tab => dev.tap_combo(&[], 15),
                    Shortcut::AltTab => dev.tap_combo(&[ALT], 15),
                    Shortcut::Meta | Shortcut::Spotlight => dev.tap_combo(&[], SUPER),
                    Shortcut::Fullscreen => dev.tap_combo(&[], 87), // F11
                    Shortcut::Copy => dev.tap_combo(&[CTRL], 46),
                    Shortcut::Paste => dev.tap_combo(&[CTRL], 47),
                    Shortcut::Cut => dev.tap_combo(&[CTRL], 45),
                    Shortcut::Undo => dev.tap_combo(&[CTRL], 44),
                    Shortcut::Redo => dev.tap_combo(&[CTRL, SHIFT], 44),
                    Shortcut::SelectAll => dev.tap_combo(&[CTRL], 30),
                    Shortcut::CloseWindow => dev.tap_combo(&[ALT], 62), // Alt+F4
                    Shortcut::ShowDesktop => dev.tap_combo(&[SUPER], 32), // Super+D
                    Shortcut::Enter => dev.tap_combo(&[], 28),
                    Shortcut::Backspace => dev.tap_combo(&[], 14),
                    Shortcut::Delete => dev.tap_combo(&[], 111),
                    Shortcut::ArrowUp => dev.tap_combo(&[], 103),
                    Shortcut::ArrowDown => dev.tap_combo(&[], 108),
                    Shortcut::ArrowLeft => dev.tap_combo(&[], 105),
                    Shortcut::ArrowRight => dev.tap_combo(&[], 106),
                    Shortcut::PageUp => dev.tap_combo(&[], 104),
                    Shortcut::PageDown => dev.tap_combo(&[], 109),
                    Shortcut::Home => dev.tap_combo(&[], 102),
                    Shortcut::End => dev.tap_combo(&[], 107),
                    Shortcut::VolumeUp => dev.tap_combo(&[], 115),
                    Shortcut::VolumeDown => dev.tap_combo(&[], 114),
                    Shortcut::VolumeMute => dev.tap_combo(&[], 113),
                }
            }
        }
    }

    fn release_all(&mut self) {
        let Some(dev) = self.uinput.as_mut() else {
            return;
        };
        if self.left_down {
            self.left_down = false;
            let _ = dev.emit(EV_KEY, BTN_LEFT, 0);
        }
        if self.right_down {
            self.right_down = false;
            let _ = dev.emit(EV_KEY, BTN_RIGHT, 0);
        }
        if self.middle_down {
            self.middle_down = false;
            let _ = dev.emit(EV_KEY, BTN_MIDDLE, 0);
        }
        let _ = dev.syn();
    }

    fn is_available(&self) -> bool {
        self.uinput.is_some() || linux_input_permission()
    }

    fn permissions(&self) -> PermissionStatus {
        PermissionStatus {
            screen_capture: true,
            input_control: self.is_available(),
        }
    }
}
