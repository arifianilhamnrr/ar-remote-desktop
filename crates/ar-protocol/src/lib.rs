//! Wire protocol types shared by the Rust host, the Rust client API and Flutter.
//!
//! Everything crossing a process or network boundary lives here so the
//! Dart side never needs to re-implement protocol or pairing logic.

pub mod config;
pub mod device;
pub mod error;
pub mod input;
pub mod pairing;
pub mod signaling;
pub mod telemetry;

pub use config::SessionConfig;
pub use device::{DeviceInfo, HostOs};
pub use error::ProtocolError;
pub use input::{ButtonAction, InputEvent, KeyModifiers, MouseButton, Shortcut};
pub use pairing::{PairingRequest, PairingResult, PairingSession, QrPayload};
pub use signaling::{ControlCommand, SignalingMessage};
pub use telemetry::{EncoderMode, Telemetry};

/// Current protocol version. Bump when wire types change incompatibly.
pub const PROTOCOL_VERSION: u8 = 1;

/// Encode a message with bincode (compact, deterministic, LAN-friendly).
pub fn encode<T: serde::Serialize>(value: &T) -> Result<Vec<u8>, ProtocolError> {
    bincode::serde::encode_to_vec(value, bincode::config::standard())
        .map_err(|e| ProtocolError::Serialization(e.to_string()))
}

/// Decode a message previously produced by [`encode`].
pub fn decode<T: serde::de::DeserializeOwned>(bytes: &[u8]) -> Result<T, ProtocolError> {
    bincode::serde::decode_from_slice(bytes, bincode::config::standard())
        .map(|(value, _)| value)
        .map_err(|e| ProtocolError::Serialization(e.to_string()))
}
