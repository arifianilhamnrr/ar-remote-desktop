use crate::config::SessionConfig;
use crate::device::{DeviceInfo, HostOs};
use crate::input::InputEvent;
use crate::pairing::{PairingRequest, PairingResult};
use crate::telemetry::Telemetry;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ControlCommand {
    SetQuality(SessionConfig),
    /// Adjust video encoder bitrate live in kbps (`500..=25000`) without restarting stream.
    SetBitrate(u32),
    RequestKeyframe,
    MuteAudio(bool),
    SwitchMonitor(u8),
    /// Adjust host-side capture viewport zoom (`1.0..=4.0`) and smooth follow-cursor tracking.
    SetViewport {
        zoom: f32,
        follow_cursor: bool,
    },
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
    /// Host -> client live notification whenever laptop hotkeys or GUI change zoom/follow-cursor.
    ViewportStatus {
        zoom: f32,
        follow_cursor: bool,
    },
    /// Host -> client live remote-input readiness (Accessibility permission + Host toggle + OS).
    InputStatus {
        enabled: bool,
        accessibility_granted: bool,
        host_os: HostOs,
    },
    Telemetry(Telemetry),
    Input {
        event: InputEvent,
    },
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

        let viewport_cmd =
            r#"{"type":"control","command":{"set_viewport":{"zoom":2.0,"follow_cursor":true}}}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(viewport_cmd).expect("set_viewport"),
            SignalingMessage::Control {
                command: ControlCommand::SetViewport {
                    zoom,
                    follow_cursor: true,
                }
            } if (zoom - 2.0).abs() < 0.001
        ));

        let vp_status_json = serde_json::to_string(&SignalingMessage::ViewportStatus {
            zoom: 1.5,
            follow_cursor: true,
        })
        .expect("viewport_status json");
        let parsed_vp: serde_json::Value = serde_json::from_str(&vp_status_json).unwrap();
        assert_eq!(parsed_vp["type"], "viewport_status");
        assert_eq!(parsed_vp["zoom"], 1.5);
        assert_eq!(parsed_vp["follow_cursor"], true);

        let br_cmd = r#"{"type":"control","command":{"set_bitrate":12000}}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(br_cmd).expect("set_bitrate"),
            SignalingMessage::Control {
                command: ControlCommand::SetBitrate(12_000)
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

        // Remote input JSON envelopes sent by Flutter client over WS / DataChannel.
        let move_rel = r#"{"type":"input","event":{"mouse_move_rel":{"dx":0.02,"dy":-0.01}}}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(move_rel).expect("mouse_move_rel"),
            SignalingMessage::Input {
                event: InputEvent::MouseMoveRel { .. }
            }
        ));

        let click = r#"{"type":"input","event":{"mouse_button":{"button":"right","action":"down"}}}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(click).expect("mouse_button"),
            SignalingMessage::Input {
                event: InputEvent::MouseButton {
                    button: crate::input::MouseButton::Right,
                    action: crate::input::ButtonAction::Down,
                }
            }
        ));

        let scroll = r#"{"type":"input","event":{"mouse_scroll":{"dx":0,"dy":-24}}}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(scroll).expect("mouse_scroll"),
            SignalingMessage::Input {
                event: InputEvent::MouseScroll { dx: 0, dy: -24 }
            }
        ));

        let text = r#"{"type":"input","event":{"text":"halo dunia"}}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(text).expect("text"),
            SignalingMessage::Input {
                event: InputEvent::Text(ref s)
            } if s == "halo dunia"
        ));

        let shortcut = r#"{"type":"input","event":{"shortcut":"alt_tab"}}"#;
        assert!(matches!(
            serde_json::from_str::<SignalingMessage>(shortcut).expect("shortcut"),
            SignalingMessage::Input {
                event: InputEvent::Shortcut(crate::input::Shortcut::AltTab)
            }
        ));

        let status_json = serde_json::to_string(&SignalingMessage::InputStatus {
            enabled: true,
            accessibility_granted: true,
            host_os: HostOs::MacOS,
        })
        .expect("input_status json");
        let parsed_status: serde_json::Value = serde_json::from_str(&status_json).unwrap();
        assert_eq!(parsed_status["type"], "input_status");
        assert_eq!(parsed_status["enabled"], true);
        assert_eq!(parsed_status["accessibility_granted"], true);
        assert_eq!(parsed_status["host_os"], "macos");
    }
}
