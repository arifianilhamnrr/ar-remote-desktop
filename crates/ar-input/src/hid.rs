//! USB HID Usage Page 0x07 (Keyboard/Keypad) mapping tables shared across
//! macOS (`kVK_*`), Linux (`KEY_*` / `evdev`), and Windows (`VK_*`).

/// Common USB HID usage IDs for keys used in shortcuts and virtual keyboards.
#[allow(dead_code)]
pub mod usage {
    pub const A: u16 = 0x04;
    pub const C: u16 = 0x06;
    pub const D: u16 = 0x07;
    pub const F: u16 = 0x09;
    pub const V: u16 = 0x19;
    pub const W: u16 = 0x1A;
    pub const X: u16 = 0x1B;
    pub const Y: u16 = 0x1C;
    pub const Z: u16 = 0x1D;
    pub const ENTER: u16 = 0x28;
    pub const ESCAPE: u16 = 0x29;
    pub const BACKSPACE: u16 = 0x2A;
    pub const TAB: u16 = 0x2B;
    pub const SPACE: u16 = 0x2C;
    pub const F1: u16 = 0x3A;
    pub const F4: u16 = 0x3D;
    pub const F11: u16 = 0x44;
    pub const HOME: u16 = 0x4A;
    pub const PAGE_UP: u16 = 0x4B;
    pub const DELETE: u16 = 0x4C;
    pub const END: u16 = 0x4D;
    pub const PAGE_DOWN: u16 = 0x4E;
    pub const RIGHT_ARROW: u16 = 0x4F;
    pub const LEFT_ARROW: u16 = 0x50;
    pub const DOWN_ARROW: u16 = 0x51;
    pub const UP_ARROW: u16 = 0x52;
    pub const LEFT_CTRL: u16 = 0xE0;
    pub const LEFT_SHIFT: u16 = 0xE1;
    pub const LEFT_ALT: u16 = 0xE2;
    pub const LEFT_GUI: u16 = 0xE3;
}

/// Map a USB HID keyboard usage ID (`0x04..=0xE7`) to a macOS Carbon/CG virtual keycode (`kVK_*`).
pub fn hid_to_macos_vk(hid: u16) -> Option<u16> {
    let vk = match hid {
        // Letters A..Z (ANSI layout)
        0x04 => 0x00, // A
        0x05 => 0x0B, // B
        0x06 => 0x08, // C
        0x07 => 0x02, // D
        0x08 => 0x0E, // E
        0x09 => 0x03, // F
        0x0A => 0x05, // G
        0x0B => 0x04, // H
        0x0C => 0x22, // I
        0x0D => 0x26, // J
        0x0E => 0x28, // K
        0x0F => 0x25, // L
        0x10 => 0x2E, // M
        0x11 => 0x2D, // N
        0x12 => 0x1F, // O
        0x13 => 0x23, // P
        0x14 => 0x0C, // Q
        0x15 => 0x0F, // R
        0x16 => 0x01, // S
        0x17 => 0x11, // T
        0x18 => 0x20, // U
        0x19 => 0x09, // V
        0x1A => 0x0D, // W
        0x1B => 0x07, // X
        0x1C => 0x10, // Y
        0x1D => 0x06, // Z
        // Digits 1..0
        0x1E => 0x12, // 1
        0x1F => 0x13, // 2
        0x20 => 0x14, // 3
        0x21 => 0x15, // 4
        0x22 => 0x17, // 5
        0x23 => 0x16, // 6
        0x24 => 0x1A, // 7
        0x25 => 0x1C, // 8
        0x26 => 0x19, // 9
        0x27 => 0x1D, // 0
        // Control & editing
        0x28 => 0x24, // Return
        0x29 => 0x35, // Escape
        0x2A => 0x33, // Delete (Backspace)
        0x2B => 0x30, // Tab
        0x2C => 0x31, // Space
        0x2D => 0x1B, // Minus
        0x2E => 0x18, // Equal
        0x2F => 0x21, // LeftBracket
        0x30 => 0x1E, // RightBracket
        0x31 => 0x2A, // Backslash
        0x33 => 0x29, // Semicolon
        0x34 => 0x27, // Quote
        0x35 => 0x32, // Grave
        0x36 => 0x2B, // Comma
        0x37 => 0x2F, // Period
        0x38 => 0x2C, // Slash
        0x39 => 0x39, // CapsLock
        // Function keys F1..F12
        0x3A => 0x7A, // F1
        0x3B => 0x78, // F2
        0x3C => 0x63, // F3
        0x3D => 0x76, // F4
        0x3E => 0x60, // F5
        0x3F => 0x61, // F6
        0x40 => 0x62, // F7
        0x41 => 0x64, // F8
        0x42 => 0x65, // F9
        0x43 => 0x6D, // F10
        0x44 => 0x67, // F11
        0x45 => 0x6F, // F12
        // Navigation
        0x4A => 0x73, // Home
        0x4B => 0x74, // PageUp
        0x4C => 0x75, // ForwardDelete
        0x4D => 0x77, // End
        0x4E => 0x79, // PageDown
        0x4F => 0x7C, // RightArrow
        0x50 => 0x7B, // LeftArrow
        0x51 => 0x7D, // DownArrow
        0x52 => 0x7E, // UpArrow
        // Volume keys (macOS special keycodes)
        0x7F => 0x4A, // Mute
        0x80 => 0x48, // VolumeUp
        0x81 => 0x49, // VolumeDown
        // Modifiers
        0xE0 => 0x3B, // LeftControl
        0xE1 => 0x38, // LeftShift
        0xE2 => 0x3A, // LeftOption
        0xE3 => 0x37, // LeftCommand
        0xE4 => 0x3E, // RightControl
        0xE5 => 0x3C, // RightShift
        0xE6 => 0x3D, // RightOption
        0xE7 => 0x36, // RightCommand
        _ => return None,
    };
    Some(vk)
}

/// Map a USB HID keyboard usage ID (`0x04..=0xE7`) to a Linux `evdev` `KEY_*` code.
pub fn hid_to_linux_evdev(hid: u16) -> Option<u16> {
    let key = match hid {
        0x04 => 30,  // KEY_A
        0x05 => 48,  // KEY_B
        0x06 => 46,  // KEY_C
        0x07 => 32,  // KEY_D
        0x08 => 18,  // KEY_E
        0x09 => 33,  // KEY_F
        0x0A => 34,  // KEY_G
        0x0B => 35,  // KEY_H
        0x0C => 23,  // KEY_I
        0x0D => 36,  // KEY_J
        0x0E => 37,  // KEY_K
        0x0F => 38,  // KEY_L
        0x10 => 50,  // KEY_M
        0x11 => 49,  // KEY_N
        0x12 => 24,  // KEY_O
        0x13 => 25,  // KEY_P
        0x14 => 16,  // KEY_Q
        0x15 => 19,  // KEY_R
        0x16 => 31,  // KEY_S
        0x17 => 20,  // KEY_T
        0x18 => 22,  // KEY_U
        0x19 => 47,  // KEY_V
        0x1A => 17,  // KEY_W
        0x1B => 45,  // KEY_X
        0x1C => 21,  // KEY_Y
        0x1D => 44,  // KEY_Z
        0x1E => 2,   // KEY_1
        0x1F => 3,   // KEY_2
        0x20 => 4,   // KEY_3
        0x21 => 5,   // KEY_4
        0x22 => 6,   // KEY_5
        0x23 => 7,   // KEY_6
        0x24 => 8,   // KEY_7
        0x25 => 9,   // KEY_8
        0x26 => 10,  // KEY_9
        0x27 => 11,  // KEY_0
        0x28 => 28,  // KEY_ENTER
        0x29 => 1,   // KEY_ESC
        0x2A => 14,  // KEY_BACKSPACE
        0x2B => 15,  // KEY_TAB
        0x2C => 57,  // KEY_SPACE
        0x2D => 12,  // KEY_MINUS
        0x2E => 13,  // KEY_EQUAL
        0x2F => 26,  // KEY_LEFTBRACE
        0x30 => 27,  // KEY_RIGHTBRACE
        0x31 => 43,  // KEY_BACKSLASH
        0x33 => 39,  // KEY_SEMICOLON
        0x34 => 40,  // KEY_APOSTROPHE
        0x35 => 41,  // KEY_GRAVE
        0x36 => 51,  // KEY_COMMA
        0x37 => 52,  // KEY_DOT
        0x38 => 53,  // KEY_SLASH
        0x39 => 58,  // KEY_CAPSLOCK
        0x3A => 59,  // KEY_F1
        0x3B => 60,  // KEY_F2
        0x3C => 61,  // KEY_F3
        0x3D => 62,  // KEY_F4
        0x3E => 63,  // KEY_F5
        0x3F => 64,  // KEY_F6
        0x40 => 65,  // KEY_F7
        0x41 => 66,  // KEY_F8
        0x42 => 67,  // KEY_F9
        0x43 => 68,  // KEY_F10
        0x44 => 87,  // KEY_F11
        0x45 => 88,  // KEY_F12
        0x4A => 102, // KEY_HOME
        0x4B => 104, // KEY_PAGEUP
        0x4C => 111, // KEY_DELETE
        0x4D => 107, // KEY_END
        0x4E => 109, // KEY_PAGEDOWN
        0x4F => 106, // KEY_RIGHT
        0x50 => 105, // KEY_LEFT
        0x51 => 108, // KEY_DOWN
        0x52 => 103, // KEY_UP
        0x7F => 113, // KEY_MUTE
        0x80 => 115, // KEY_VOLUMEUP
        0x81 => 114, // KEY_VOLUMEDOWN
        0xE0 => 29,  // KEY_LEFTCTRL
        0xE1 => 42,  // KEY_LEFTSHIFT
        0xE2 => 56,  // KEY_LEFTALT
        0xE3 => 125, // KEY_LEFTMETA
        0xE4 => 97,  // KEY_RIGHTCTRL
        0xE5 => 54,  // KEY_RIGHTSHIFT
        0xE6 => 100, // KEY_RIGHTALT
        0xE7 => 126, // KEY_RIGHTMETA
        _ => return None,
    };
    Some(key)
}

/// Map a USB HID keyboard usage ID (`0x04..=0xE7`) to a Win32 Virtual-Key (`VK_*`) code.
pub fn hid_to_win_vk(hid: u16) -> Option<u16> {
    let vk = match hid {
        0x04..=0x1D => 0x41 + (hid - 0x04), // 'A'..'Z'
        0x1E..=0x26 => 0x31 + (hid - 0x1E), // '1'..'9'
        0x27 => 0x30,                       // '0'
        0x28 => 0x0D,                       // VK_RETURN
        0x29 => 0x1B,                       // VK_ESCAPE
        0x2A => 0x08,                       // VK_BACK
        0x2B => 0x09,                       // VK_TAB
        0x2C => 0x20,                       // VK_SPACE
        0x2D => 0xBD,                       // VK_OEM_MINUS
        0x2E => 0xBB,                       // VK_OEM_PLUS
        0x2F => 0xDB,                       // VK_OEM_4 '['
        0x30 => 0xDD,                       // VK_OEM_6 ']'
        0x31 => 0xDC,                       // VK_OEM_5 '\'
        0x33 => 0xBA,                       // VK_OEM_1 ';'
        0x34 => 0xDE,                       // VK_OEM_7 '\''
        0x35 => 0xC0,                       // VK_OEM_3 '`'
        0x36 => 0xBC,                       // VK_OEM_COMMA
        0x37 => 0xBE,                       // VK_OEM_PERIOD
        0x38 => 0xBF,                       // VK_OEM_2 '/'
        0x39 => 0x14,                       // VK_CAPITAL
        0x3A..=0x45 => 0x70 + (hid - 0x3A), // VK_F1..VK_F12
        0x4A => 0x24,                       // VK_HOME
        0x4B => 0x21,                       // VK_PRIOR (PageUp)
        0x4C => 0x2E,                       // VK_DELETE
        0x4D => 0x23,                       // VK_END
        0x4E => 0x22,                       // VK_NEXT (PageDown)
        0x4F => 0x27,                       // VK_RIGHT
        0x50 => 0x25,                       // VK_LEFT
        0x51 => 0x28,                       // VK_DOWN
        0x52 => 0x26,                       // VK_UP
        0x7F => 0xAD,                       // VK_VOLUME_MUTE
        0x80 => 0xAF,                       // VK_VOLUME_UP
        0x81 => 0xAE,                       // VK_VOLUME_DOWN
        0xE0 => 0xA2,                       // VK_LCONTROL
        0xE1 => 0xA0,                       // VK_LSHIFT
        0xE2 => 0xA4,                       // VK_LMENU
        0xE3 => 0x5B,                       // VK_LWIN
        0xE4 => 0xA3,                       // VK_RCONTROL
        0xE5 => 0xA1,                       // VK_RSHIFT
        0xE6 => 0xA5,                       // VK_RMENU
        0xE7 => 0x5C,                       // VK_RWIN
        _ => return None,
    };
    Some(vk)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn common_keys_map_across_all_three_platforms() {
        for hid in [
            usage::A,
            usage::C,
            usage::V,
            usage::ENTER,
            usage::ESCAPE,
            usage::BACKSPACE,
            usage::TAB,
            usage::SPACE,
            usage::F11,
            usage::UP_ARROW,
            usage::DOWN_ARROW,
            usage::LEFT_ARROW,
            usage::RIGHT_ARROW,
            usage::LEFT_GUI,
        ] {
            assert!(hid_to_macos_vk(hid).is_some(), "macOS missing HID {hid:#x}");
            assert!(
                hid_to_linux_evdev(hid).is_some(),
                "Linux missing HID {hid:#x}"
            );
            assert!(hid_to_win_vk(hid).is_some(), "Windows missing HID {hid:#x}");
        }
    }
}
