//! mDNS advertisement (`_ar-remote._tcp.local.`) and browsing.
//!
//! QR/manual IP remain the fallback when a router blocks multicast.

use crate::discovery::DiscoveryRecord;
use crate::TransportError;
use ar_protocol::device::DeviceInfo;
use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};
use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr};
use std::time::{Duration, Instant};

pub const SERVICE_TYPE: &str = "_ar-remote._tcp.local.";

/// Prioritize routable private LAN IPv4 addresses (192.168.x.x, 10.x.x.x, 172.16-31.x.x)
/// and exclude loopback/link-local addresses that an iPhone cannot reach.
pub fn rank_lan_addresses<I>(addrs: I) -> Vec<String>
where
    I: IntoIterator<Item = IpAddr>,
{
    let mut v4_private = Vec::new();
    let mut v4_other = Vec::new();
    for ip in addrs {
        if let IpAddr::V4(v4) = ip {
            if v4.is_loopback() || v4.is_link_local() || v4.is_unspecified() {
                continue;
            }
            if is_rfc1918(v4) {
                v4_private.push(v4.to_string());
            } else {
                v4_other.push(v4.to_string());
            }
        }
    }
    v4_private.sort();
    v4_private.dedup();
    v4_other.sort();
    v4_other.dedup();
    v4_private.extend(v4_other);
    v4_private
}

fn is_rfc1918(ip: Ipv4Addr) -> bool {
    let [a, b, _, _] = ip.octets();
    a == 10 || (a == 192 && b == 168) || (a == 172 && (16..=31).contains(&b))
}

pub struct MdnsDiscovery {
    daemon: ServiceDaemon,
}

impl MdnsDiscovery {
    pub fn new() -> Result<Self, TransportError> {
        let daemon = ServiceDaemon::new()
            .map_err(|e| TransportError::Signaling(format!("mDNS daemon: {e}")))?;
        Ok(Self { daemon })
    }

    pub fn advertise(&self, device: &DeviceInfo) -> Result<(), TransportError> {
        let parsed: Vec<IpAddr> = device
            .addresses
            .iter()
            .filter_map(|ip| ip.parse::<IpAddr>().ok())
            .filter(|ip| !ip.is_loopback())
            .collect();
        let addresses: Vec<IpAddr> = if parsed.is_empty() {
            device
                .addresses
                .iter()
                .filter_map(|ip| ip.parse::<IpAddr>().ok())
                .collect()
        } else {
            parsed
        };
        if addresses.is_empty() {
            return Err(TransportError::Signaling(
                "no routable address for mDNS advertisement".into(),
            ));
        }
        let mut properties = HashMap::new();
        properties.insert("name".to_owned(), device.name.clone());
        properties.insert("os".to_owned(), device.os.badge().to_owned());
        properties.insert("version".to_owned(), device.os_version.clone());
        properties.insert("device_id".to_owned(), device.device_id.clone());

        let host = format!("{}.local.", device.device_id);
        let service = ServiceInfo::new(
            SERVICE_TYPE,
            &device.device_id,
            &host,
            &addresses[..],
            device.port,
            Some(properties),
        )
        .map_err(|e| TransportError::Signaling(format!("mDNS service info: {e}")))?;

        self.daemon
            .register(service)
            .map_err(|e| TransportError::Signaling(format!("mDNS register: {e}")))?;
        Ok(())
    }

    pub fn shutdown(self) {
        let _ = self.daemon.shutdown();
    }

    /// Collect resolved hosts for up to `timeout`. Results are deduplicated.
    pub fn browse_once(&self, timeout: Duration) -> Vec<DiscoveryRecord> {
        let receiver = match self.daemon.browse(SERVICE_TYPE) {
            Ok(receiver) => receiver,
            Err(_) => return Vec::new(),
        };
        let deadline = Instant::now() + timeout;
        let mut records: Vec<DiscoveryRecord> = Vec::new();
        while let Ok(event) =
            receiver.recv_timeout(deadline.saturating_duration_since(Instant::now()))
        {
            match event {
                ServiceEvent::ServiceResolved(info) => {
                    let name = info
                        .get_property_val_str("name")
                        .unwrap_or_else(|| info.get_fullname());
                    let os = info
                        .get_property_val_str("os")
                        .unwrap_or("UNKNOWN");
                    let version = info
                        .get_property_val_str("version")
                        .unwrap_or("");
                    let device_id = info
                        .get_property_val_str("device_id")
                        .unwrap_or_else(|| info.get_fullname());
                    if records.iter().any(|r| r.device.device_id == device_id) {
                        continue;
                    }
                    let ranked = rank_lan_addresses(
                        info.get_addresses().iter().map(|scoped| scoped.to_ip_addr()),
                    );
                    let addresses = if ranked.is_empty() {
                        info.get_addresses().iter().map(ToString::to_string).collect()
                    } else {
                        ranked
                    };
                    records.push(DiscoveryRecord {
                        device: DeviceInfo {
                            device_id: device_id.to_owned(),
                            name: name.to_owned(),
                            os: match os {
                                "MACOS" => ar_protocol::device::HostOs::MacOS,
                                "LINUX" => ar_protocol::device::HostOs::Linux,
                                "WIN" => ar_protocol::device::HostOs::Windows,
                                _ => ar_protocol::device::HostOs::Unknown,
                            },
                            os_version: version.to_owned(),
                            addresses,
                            port: info.get_port(),
                        },
                        paired: false,
                        rtt_ms: None,
                    });
                }
                ServiceEvent::ServiceRemoved(..) | ServiceEvent::SearchStopped(_) => break,
                _ => {}
            }
            if Instant::now() >= deadline {
                break;
            }
        }
        records
    }
}
