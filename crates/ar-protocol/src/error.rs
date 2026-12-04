use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum ProtocolError {
    #[error("unsupported protocol version: {0}")]
    UnsupportedVersion(u8),

    #[error("invalid QR payload: {0}")]
    InvalidQrPayload(String),

    #[error("invalid pairing PIN: {0}")]
    InvalidPin(String),

    #[error("pairing session has expired")]
    PairingExpired,

    #[error("pairing token has already been consumed")]
    PairingConsumed,

    #[error("invalid session config: {0}")]
    InvalidConfig(String),

    #[error("serialization failed: {0}")]
    Serialization(String),
}
