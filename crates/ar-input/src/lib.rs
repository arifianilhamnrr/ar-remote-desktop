//! Input injection. All events arrive normalized from `ar-protocol`; mapping
//! to CGEvent / libei / uinput / SendInput happens in platform modules.

pub use ar_protocol::input::InputEvent;
use serde::Serialize;
use thiserror::Error;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct PermissionStatus {
    /// macOS Screen Recording / Linux portal session.
    pub screen_capture: bool,
    /// macOS Accessibility / Linux RemoteDesktop portal.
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

pub trait InputInjector {
    fn inject(&mut self, event: InputEvent) -> Result<(), InputError>;
    fn is_available(&self) -> bool;
    fn permissions(&self) -> PermissionStatus;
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
}
