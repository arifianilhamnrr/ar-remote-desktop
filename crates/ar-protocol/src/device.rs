use serde::{Deserialize, Serialize};
use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HostOs {
    #[serde(rename = "macos", alias = "mac_o_s")]
    MacOS,
    Linux,
    Windows,
    Ios,
    Android,
    Unknown,
}

impl HostOs {
    /// Short uppercase badge shown in the Neobrutalism discovery cards.
    pub fn badge(&self) -> &'static str {
        match self {
            HostOs::MacOS => "MACOS",
            HostOs::Linux => "LINUX",
            HostOs::Windows => "WIN",
            HostOs::Ios => "IOS",
            HostOs::Android => "ANDROID",
            HostOs::Unknown => "UNKNOWN",
        }
    }
}

impl fmt::Display for HostOs {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.badge())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeviceInfo {
    pub device_id: String,
    pub name: String,
    pub os: HostOs,
    pub os_version: String,
    /// All reachable local addresses (Wi-Fi + USB tethering may both exist).
    pub addresses: Vec<String>,
    pub port: u16,
}

impl DeviceInfo {
    pub fn is_host(&self) -> bool {
        matches!(self.os, HostOs::MacOS | HostOs::Linux | HostOs::Windows)
    }
}
