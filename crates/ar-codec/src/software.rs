//! Low-latency software encoder profile used when hardware probe fails.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SoftwareEncoderConfig {
    pub preset: &'static str,
    pub tune: &'static str,
    pub max_threads: usize,
    pub sliced_threads: bool,
    pub intra_refresh: bool,
    pub zerolatency: bool,
}

impl SoftwareEncoderConfig {
    /// Never consume more than half the CPU cores (and at most 4), so the
    /// game keeps enough headroom on the Hackintosh.
    pub fn from_cpu_budget(cpu_cores: usize) -> Self {
        Self {
            preset: "ultrafast",
            tune: "zerolatency",
            max_threads: (cpu_cores / 2).clamp(1, 4),
            sliced_threads: true,
            intra_refresh: true,
            zerolatency: true,
        }
    }
}

impl Default for SoftwareEncoderConfig {
    fn default() -> Self {
        Self::from_cpu_budget(std::thread::available_parallelism().map_or(4, |n| n.get()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn thread_cap_is_min_four_and_half_cores() {
        assert_eq!(SoftwareEncoderConfig::from_cpu_budget(16).max_threads, 4);
        assert_eq!(SoftwareEncoderConfig::from_cpu_budget(6).max_threads, 3);
        assert_eq!(SoftwareEncoderConfig::from_cpu_budget(2).max_threads, 1);
        assert_eq!(SoftwareEncoderConfig::from_cpu_budget(1).max_threads, 1);
    }

    #[test]
    fn profile_is_low_latency() {
        let config = SoftwareEncoderConfig::default();
        assert_eq!(config.preset, "ultrafast");
        assert_eq!(config.tune, "zerolatency");
        assert!(config.zerolatency && config.sliced_threads && config.intra_refresh);
    }
}
