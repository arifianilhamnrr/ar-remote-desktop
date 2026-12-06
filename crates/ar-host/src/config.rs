use crate::HostError;
use ar_protocol::SessionConfig;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// Default permanent unattended-access password (editable/disableable in Host GUI & `host.toml`).
pub const DEFAULT_ACCESS_PASSWORD: &str = "2743426";

fn default_access_password() -> Option<String> {
    Some(DEFAULT_ACCESS_PASSWORD.to_owned())
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HostConfig {
    pub host_name: String,
    pub bind_addr: String,
    pub port: u16,
    pub quality: SessionConfig,
    pub pairing_ttl_ms: u64,
    pub trusted_devices: Vec<String>,
    /// Reusable permanent password for unattended pairing (e.g. broken laptop screen).
    /// Set to `None` or empty string to require one-time QR / 6-digit PIN only.
    #[serde(default = "default_access_password")]
    pub access_password: Option<String>,
}

impl Default for HostConfig {
    fn default() -> Self {
        Self {
            host_name: "AR-HACKINTOSH".into(),
            bind_addr: "0.0.0.0".into(),
            port: 7878,
            quality: SessionConfig::default(),
            pairing_ttl_ms: 300_000,
            trusted_devices: Vec::new(),
            access_password: default_access_password(),
        }
    }
}

impl HostConfig {
    pub fn validate(&self) -> Result<(), HostError> {
        if self.host_name.trim().is_empty() {
            return Err(HostError::Config("host_name must not be empty".into()));
        }
        if self.port == 0 {
            return Err(HostError::Config("port must be non-zero".into()));
        }
        self.quality
            .validate()
            .map_err(|e| HostError::Config(e.to_string()))
    }

    pub fn load(path: &Path) -> Result<Self, HostError> {
        let text = std::fs::read_to_string(path)?;
        let config: Self = toml::from_str(&text)
            .map_err(|e| HostError::Config(format!("{}: {e}", path.display())))?;
        config.validate()?;
        Ok(config)
    }

    pub fn save(&self, path: &Path) -> Result<(), HostError> {
        self.validate()?;
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let text = toml::to_string_pretty(self)
            .map_err(|e| HostError::Config(format!("TOML serialization failed: {e}")))?;
        std::fs::write(path, text)?;
        Ok(())
    }

    /// Standard per-user host configuration file (`~/.config/ar-remote-desktop/host.toml`
    /// on macOS/Linux, `%APPDATA%/ar-remote-desktop/host.toml` on Windows).
    pub fn default_config_path() -> Option<PathBuf> {
        #[cfg(target_os = "windows")]
        let base = std::env::var_os("APPDATA").map(PathBuf::from);
        #[cfg(not(target_os = "windows"))]
        let base = std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config"));
        base.map(|dir| dir.join("ar-remote-desktop").join("host.toml"))
    }

    pub fn load_or_default() -> Self {
        Self::default_config_path()
            .and_then(|p| Self::load(&p).ok())
            .unwrap_or_default()
    }

    pub fn save_default(&self) -> Result<(), HostError> {
        let Some(path) = Self::default_config_path() else {
            return Ok(());
        };
        self.save(&path)
    }

    /// Normalized permanent password (`None` when disabled or blank).
    pub fn normalized_password(&self) -> Option<String> {
        self.access_password
            .as_deref()
            .map(str::trim)
            .filter(|s| s.len() >= 4)
            .map(str::to_owned)
    }

    pub fn trust_device(&mut self, device_id: &str) {
        if !self.trusted_devices.iter().any(|d| d == device_id) {
            self.trusted_devices.push(device_id.to_owned());
        }
    }

    pub fn revoke_device(&mut self, device_id: &str) {
        self.trusted_devices.retain(|d| d != device_id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_toml_round_trip() {
        let mut config = HostConfig::default();
        config.trust_device("iphone-ar");
        let text = toml::to_string_pretty(&config).unwrap();
        let parsed: HostConfig = toml::from_str(&text).unwrap();
        assert_eq!(parsed, config);
    }

    #[test]
    fn trust_and_revoke() {
        let mut config = HostConfig::default();
        config.trust_device("iphone-ar");
        config.trust_device("iphone-ar");
        assert_eq!(config.trusted_devices.len(), 1);
        config.revoke_device("iphone-ar");
        assert!(config.trusted_devices.is_empty());
    }

    #[test]
    fn invalid_config_is_rejected() {
        let config = HostConfig {
            port: 0,
            ..HostConfig::default()
        };
        assert!(config.validate().is_err());
    }
}
