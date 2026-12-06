use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MouseButton {
    Left,
    Right,
    Middle,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ButtonAction {
    Down,
    Up,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyModifiers {
    pub ctrl: bool,
    pub shift: bool,
    pub alt: bool,
    pub meta: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Shortcut {
    Escape,
    Tab,
    AltTab,
    Meta,
    Fullscreen,
    Copy,
    Paste,
    Cut,
    Undo,
    Redo,
    SelectAll,
    Enter,
    Backspace,
    Delete,
    CloseWindow,
    Spotlight,
    ShowDesktop,
    ArrowUp,
    ArrowDown,
    ArrowLeft,
    ArrowRight,
    PageUp,
    PageDown,
    Home,
    End,
    VolumeUp,
    VolumeDown,
    VolumeMute,
}

/// Normalized input event. Coordinates are `0.0..=1.0` of the host screen,
/// deltas are in normalized units as well; platform mapping lives in `ar-input`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
// Externally tagged: bincode is not self-describing, so internally tagged
// enums cannot be decoded by it. JSON output remains snake_case.
#[serde(rename_all = "snake_case")]
pub enum InputEvent {
    MouseMoveAbs { x: f32, y: f32 },
    MouseMoveRel { dx: f32, dy: f32 },
    MouseButton {
        button: MouseButton,
        action: ButtonAction,
    },
    MouseScroll { dx: i32, dy: i32 },
    Key {
        /// USB HID usage id, platform-independent.
        keycode: u16,
        action: ButtonAction,
        modifiers: KeyModifiers,
    },
    Text(String),
    Shortcut(Shortcut),
}
