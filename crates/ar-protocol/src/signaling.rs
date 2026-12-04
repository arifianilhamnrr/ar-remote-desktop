use crate::config::SessionConfig;
use crate::device::DeviceInfo;
use crate::input::InputEvent;
use crate::pairing::{PairingRequest, PairingResult};
use crate::telemetry::Telemetry;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ControlCommand {
    SetQuality(SessionConfig),
    RequestKeyframe,
    MuteAudio(bool),
    SwitchMonitor(u8),
    Disconnect,
    /// Emergency stop initiated on the host; drops media and input instantly.
    KillSwitch,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum SignalingMessage {
    Hello {
        device: DeviceInfo,
    },
    PairRequest {
        request: PairingRequest,
    },
    PairResponse {
        result: PairingResult,
    },
    Offer {
        sdp: String,
        /// Optional quality preferences; clients may omit it (serde default).
        #[serde(default)]
        config: Option<SessionConfig>,
    },
    Answer {
        sdp: String,
    },
    IceCandidate {
        candidate: String,
        sdp_mid: Option<String>,
        sdp_mline_index: Option<u16>,
    },
    Control {
        command: ControlCommand,
    },
    Telemetry(Telemetry),
    Input(InputEvent),
    Error {
        code: String,
        message: String,
    },
    Ping {
        nonce: u64,
    },
    Pong {
        nonce: u64,
    },
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{decode, encode};
    use std::collections::HashMap;

    #[test]
    fn bincode_round_trip_for_data_channel_payloads() {
        // SignalingMessage is internally tagged for human-readable WS JSON;
        // bincode cannot decode internally tagged enums. Compact binary is
        // reserved for flat data-channel payloads such as InputEvent.
        let event = InputEvent::MouseMoveAbs { x: 0.5, y: 0.25 };
        let bytes = encode(&event).unwrap();
        let decoded: InputEvent = decode(&bytes).unwrap();
        assert_eq!(decoded, event);

        let config = SessionConfig::software_budget();
        let bytes = encode(&config).unwrap();
        assert_eq!(decode::<SessionConfig>(&bytes).unwrap(), config);
    }

    #[test]
    fn offer_from_flutter_needs_no_config() {
        let message: SignalingMessage =
            serde_json::from_str(r#"{"type":"offer","sdp":"v=0..."}"#).expect("offer without config");
        assert!(matches!(
            message,
            SignalingMessage::Offer { config: None, .. }
        ));
    }

    #[test]
    fn json_uses_tagged_type_field() {
        let bytes = serde_json::to_string(&SignalingMessage::Ping { nonce: 7 }).unwrap();
        let value: HashMap<String, serde_json::Value> = serde_json::from_str(&bytes).unwrap();
        assert_eq!(value["type"], "ping");
        assert_eq!(value["nonce"], 7);
    }

    #[test]
    fn flutter_client_json_envelopes_parse_cleanly() {
        let hello = r#"{"type":"hello","device":{"device_id":"ios-client","name":"iPhone","os":"ios","os_version":"ios","addresses":[],"port":0}}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(hello).expect("hello"),
            SignalingMessage::Hello { .. }
        ));

        let answer = r#"{"type":"answer","sdp":"v=0..."}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(answer).expect("answer"),
            SignalingMessage::Answer { .. }
        ));

        let ice = r#"{"type":"ice_candidate","candidate":"candidate:1 1 UDP 1 192.168.0.5 5000 typ host","sdp_mid":"0","sdp_mline_index":0}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(ice).expect("ice"),
            SignalingMessage::IceCandidate { .. }
        ));

        let kf = r#"{"type":"control","command":"request_keyframe"}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(kf).expect("request_keyframe"),
            SignalingMessage::Control {
                command: ControlCommand::RequestKeyframe
            }
        ));

        let mute = r#"{"type":"control","command":{"mute_audio":true}}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(mute).expect("mute_audio"),
            SignalingMessage::Control {
                command: ControlCommand::MuteAudio(true)
            }
        ));

        let disc = r#"{"type":"control","command":"disconnect"}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(disc).expect("disconnect"),
            SignalingMessage::Control {
                command: ControlCommand::Disconnect
            }
        ));

        let telemetry_json = serde_json::to_string(&SignalingMessage::Telemetry(Telemetry {
            capture_fps: 30.0,
            encode_fps: 30.0,
            encoder_mode: crate::telemetry::EncoderMode::SoftwareFast,
            ..Telemetry::default()
        }))
        .expect("telemetry json");
        let parsed: serde_json::Value = serde_json::from_str(&telemetry_json).unwrap();
        assert_eq!(parsed["type"], "telemetry");
        assert_eq!(parsed["encoder_mode"], "software_fast");
    }
}
