use ar_protocol::device::DeviceInfo;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiscoveryRecord {
    pub device: DeviceInfo,
    pub paired: bool,
    pub rtt_ms: Option<u16>,
}

pub trait Discovery {
    /// mDNS browse (or a static/manual list) returns the currently reachable hosts.
    fn browse(&mut self) -> Vec<DiscoveryRecord>;
}

/// Discovery source for manual IP entry, saved hosts and tests.
#[derive(Debug, Default)]
pub struct StaticDiscovery {
    records: Vec<DiscoveryRecord>,
}

impl StaticDiscovery {
    pub fn new(records: Vec<DiscoveryRecord>) -> Self {
        Self { records }
    }

    pub fn add(&mut self, record: DiscoveryRecord) {
        if !self
            .records
            .iter()
            .any(|r| r.device.device_id == record.device.device_id)
        {
            self.records.push(record);
        }
    }

    pub fn mark_paired(&mut self, device_id: &str) {
        if let Some(record) = self
            .records
            .iter_mut()
            .find(|r| r.device.device_id == device_id)
        {
            record.paired = true;
        }
    }
}

impl Discovery for StaticDiscovery {
    fn browse(&mut self) -> Vec<DiscoveryRecord> {
        self.records.clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ar_protocol::device::HostOs;

    fn record(id: &str) -> DiscoveryRecord {
        DiscoveryRecord {
            device: DeviceInfo {
                device_id: id.into(),
                name: id.into(),
                os: HostOs::MacOS,
                os_version: "26.7.1".into(),
                addresses: vec!["192.168.1.15".into()],
                port: 7878,
            },
            paired: false,
            rtt_ms: Some(12),
        }
    }

    #[test]
    fn static_discovery_deduplicates_and_trusts_devices() {
        let mut discovery = StaticDiscovery::default();
        discovery.add(record("host-1"));
        discovery.add(record("host-1"));
        assert_eq!(discovery.browse().len(), 1);
        discovery.mark_paired("host-1");
        assert!(discovery.browse()[0].paired);
    }
}
