//! Rust-side API for the Flutter client.
//!
//! All protocol/discovery/auth logic lives in Rust; Dart only receives DTOs.

mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */

pub mod api;

pub use api::*;
