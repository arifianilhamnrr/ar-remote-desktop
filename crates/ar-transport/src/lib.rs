//! Transport contracts and an in-process loopback implementation.
//!
//! The WebRTC/DTLS-SRTP backend is added in Fase 1; keeping the contract here
//! means the host and Flutter client can be developed against one API.

pub mod discovery;
pub mod mdns;
pub mod pairing_client;
pub mod session;
pub mod signaling;
pub mod webrtc_transport;

use ar_capture::queue::BoundedQueue;
use ar_protocol::config::SessionConfig;
use ar_protocol::input::InputEvent;
use ar_protocol::signaling::{ControlCommand, SignalingMessage};
use ar_protocol::telemetry::Telemetry;
use thiserror::Error;

pub use discovery::{Discovery, DiscoveryRecord, StaticDiscovery};
pub use session::SessionState;

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum TransportError {
    #[error("transport is not connected")]
    NotConnected,
    #[error("transport is already connected")]
    AlreadyConnected,
    #[error("invalid session transition: {0}")]
    InvalidTransition(String),
    #[error("signaling failed: {0}")]
    Signaling(String),
    #[error("encryption required but unavailable")]
    EncryptionUnavailable,
}

pub trait MediaTransport {
    fn connect(&mut self, config: &SessionConfig) -> Result<(), TransportError>;
    fn send_input(&mut self, event: InputEvent) -> Result<(), TransportError>;
    fn send_control(&mut self, command: ControlCommand) -> Result<(), TransportError>;
    fn push_telemetry(&mut self, telemetry: Telemetry) -> Result<(), TransportError>;
    fn latest_telemetry(&self) -> Option<&Telemetry>;
    fn drain_signaling(&mut self) -> Vec<SignalingMessage>;
    fn disconnect(&mut self);
    fn is_connected(&self) -> bool;
}

/// Keeps the most recent `capacity` signaling messages, dropping stale ones.
#[derive(Debug)]
pub struct LoopbackTransport {
    connected: bool,
    config: Option<SessionConfig>,
    inbox: BoundedQueue<SignalingMessage>,
    telemetry: Option<Telemetry>,
}

impl LoopbackTransport {
    pub fn new(capacity: usize) -> Self {
        Self {
            connected: false,
            config: None,
            inbox: BoundedQueue::new(capacity),
            telemetry: None,
        }
    }

    pub fn config(&self) -> Option<&SessionConfig> {
        self.config.as_ref()
    }

    pub fn dropped_messages(&self) -> u64 {
        self.inbox.dropped_count()
    }
}

impl MediaTransport for LoopbackTransport {
    fn connect(&mut self, config: &SessionConfig) -> Result<(), TransportError> {
        if self.connected {
            return Err(TransportError::AlreadyConnected);
        }
        self.connected = true;
        self.config = Some(config.clone());
        self.inbox.push(SignalingMessage::Pong { nonce: 0 });
        Ok(())
    }

    fn send_input(&mut self, event: InputEvent) -> Result<(), TransportError> {
        if !self.connected {
            return Err(TransportError::NotConnected);
        }
        self.inbox.push(SignalingMessage::Input { event });
        Ok(())
    }

    fn send_control(&mut self, command: ControlCommand) -> Result<(), TransportError> {
        if !self.connected {
            return Err(TransportError::NotConnected);
        }
        self.inbox.push(SignalingMessage::Control { command });
        Ok(())
    }

    fn push_telemetry(&mut self, telemetry: Telemetry) -> Result<(), TransportError> {
        if !self.connected {
            return Err(TransportError::NotConnected);
        }
        self.telemetry = Some(telemetry);
        Ok(())
    }

    fn latest_telemetry(&self) -> Option<&Telemetry> {
        self.telemetry.as_ref()
    }

    fn drain_signaling(&mut self) -> Vec<SignalingMessage> {
        let mut messages = Vec::new();
        while let Some(message) = self.inbox.pop() {
            messages.push(message);
        }
        messages
    }

    fn disconnect(&mut self) {
        self.connected = false;
        self.config = None;
        self.inbox.clear();
        self.telemetry = None;
    }

    fn is_connected(&self) -> bool {
        self.connected
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn loopback_lifecycle() {
        let mut transport = LoopbackTransport::new(8);
        assert!(!transport.is_connected());
        assert_eq!(
            transport.send_control(ControlCommand::RequestKeyframe),
            Err(TransportError::NotConnected)
        );
        transport.connect(&SessionConfig::default()).unwrap();
        assert!(transport.is_connected());
        assert_eq!(transport.config().unwrap().fps, 60);
        transport
            .send_input(InputEvent::MouseMoveRel { dx: 0.1, dy: -0.2 })
            .unwrap();
        transport
            .push_telemetry(Telemetry {
                capture_fps: 60.0,
                ..Telemetry::default()
            })
            .unwrap();
        assert_eq!(transport.latest_telemetry().unwrap().capture_fps, 60.0);
        let messages = transport.drain_signaling();
        assert_eq!(messages.len(), 2);
        assert!(matches!(messages[1], SignalingMessage::Input { .. }));
        transport.disconnect();
        assert!(!transport.is_connected());
    }

    #[test]
    fn stale_messages_are_dropped_instead_of_blocking() {
        let mut transport = LoopbackTransport::new(2);
        transport.connect(&SessionConfig::default()).unwrap();
        for i in 0..3 {
            transport
                .send_input(InputEvent::Text(i.to_string()))
                .unwrap();
        }
        assert_eq!(transport.dropped_messages(), 2);
        let messages = transport.drain_signaling();
        assert_eq!(messages.len(), 2);
        assert!(matches!(
            messages[0],
            SignalingMessage::Input {
                event: InputEvent::Text(ref s)
            } if s == "1"
        ));
    }
}
