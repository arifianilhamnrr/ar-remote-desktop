//! Input injection. All events arrive normalized from `ar-protocol`; mapping
//! to macOS `CGEvent`, Linux `/dev/uinput` (Wayland Hyprland + X11), or
//! Windows `SendInput` happens in platform modules.

pub mod hid;

#[cfg(target_os = "macos")]
pub mod macos;

#[cfg(target_os = "linux")]
pub mod linux;

#[cfg(target_os = "windows")]
pub mod windows;

pub use ar_protocol::input::InputEvent;
use serde::Serialize;
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct PermissionStatus {
    /// macOS Screen Recording / Linux portal session.
    pub screen_capture: bool,
    /// macOS Accessibility / Linux `/dev/uinput` or portal.
    pub input_control: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum InputError {
    #[error("input control permission missing: {0}")]
    PermissionDenied(String),
    #[error("input injection unsupported on this platform")]
    Unsupported,
    #[error("injection failed: {0}")]
    InjectionFailed(String),
}

pub trait InputInjector: Send {
    fn inject(&mut self, event: InputEvent) -> Result<(), InputError>;
    /// Release any held mouse buttons or modifiers (called on disconnect or Kill-Switch).
    fn release_all(&mut self) {}
    fn is_available(&self) -> bool;
    fn permissions(&self) -> PermissionStatus;
}

/// Non-intrusive check for OS remote-input permission (macOS Accessibility,
/// Linux `/dev/uinput` or CLI fallback, Windows always true).
pub fn input_control_permission() -> bool {
    #[cfg(target_os = "macos")]
    {
        macos::accessibility_permission()
    }
    #[cfg(target_os = "linux")]
    {
        linux::linux_input_permission()
    }
    #[cfg(target_os = "windows")]
    {
        true
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
    {
        false
    }
}

/// Prompt the OS for remote-input control permission when supported (macOS
/// `AXIsProcessTrustedWithOptions`).
pub fn request_input_control_permission() -> bool {
    #[cfg(target_os = "macos")]
    {
        macos::request_accessibility_permission()
    }
    #[cfg(not(target_os = "macos"))]
    {
        input_control_permission()
    }
}

/// Construct the native platform `InputInjector` for the current host OS.
pub fn create_platform_injector() -> Box<dyn InputInjector> {
    #[cfg(target_os = "macos")]
    {
        Box::new(macos::MacosInjector::new())
    }
    #[cfg(target_os = "linux")]
    {
        Box::new(linux::LinuxInjector::new())
    }
    #[cfg(target_os = "windows")]
    {
        Box::new(windows::WindowsInjector::new())
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
    {
        Box::new(NullInjector::new(false))
    }
}

/// Records events instead of injecting them. Useful for tests and for the
/// `STREAM LOCK` mode where touch input must never reach the host.
#[derive(Debug, Default)]
pub struct NullInjector {
    events: Vec<InputEvent>,
    available: bool,
}

impl NullInjector {
    pub fn new(available: bool) -> Self {
        Self {
            events: Vec::new(),
            available,
        }
    }

    pub fn events(&self) -> &[InputEvent] {
        &self.events
    }

    pub fn take_events(&mut self) -> Vec<InputEvent> {
        std::mem::take(&mut self.events)
    }
}

impl InputInjector for NullInjector {
    fn inject(&mut self, event: InputEvent) -> Result<(), InputError> {
        if !self.available {
            return Err(InputError::Unsupported);
        }
        self.events.push(event);
        Ok(())
    }

    fn is_available(&self) -> bool {
        self.available
    }

    fn permissions(&self) -> PermissionStatus {
        PermissionStatus {
            screen_capture: self.available,
            input_control: self.available,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn null_injector_records_and_can_be_drained() {
        let mut injector = NullInjector::new(true);
        let event = InputEvent::MouseMoveAbs { x: 0.25, y: 0.5 };
        injector.inject(event.clone()).unwrap();
        assert_eq!(injector.events(), &[event.clone()]);
        assert_eq!(injector.take_events(), vec![event]);
        assert!(injector.events().is_empty());
    }

    #[test]
    fn unavailable_injector_rejects_events() {
        let mut injector = NullInjector::new(false);
        assert_eq!(
            injector.inject(InputEvent::Text("x".into())),
            Err(InputError::Unsupported)
        );
    }

    #[test]
    fn platform_injector_instantiates_and_queries_permissions_safely() {
        let mut injector = create_platform_injector();
        let perms = injector.permissions();
        assert_eq!(perms.input_control, input_control_permission());
        // release_all must be safe even when no buttons are held.
        injector.release_all();
    }
}
