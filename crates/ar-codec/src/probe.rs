//! One-frame hardware encoder probe with automatic software fallback.
//!
//! This is critical on the AMD Radeon RX Vega 8 Hackintosh: Metal rendering
//! works, but VideoToolbox hardware encoding may be missing or unstable.

use crate::CodecError;
use ar_protocol::telemetry::EncoderMode;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ProbeConfig {
    /// A hardware encode that takes longer than this is not real-time safe.
    pub max_latency: Duration,
}

impl Default for ProbeConfig {
    fn default() -> Self {
        Self {
            max_latency: Duration::from_millis(100),
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub struct EncoderProbe {
    config: ProbeConfig,
}

impl EncoderProbe {
    pub fn new(config: ProbeConfig) -> Self {
        Self { config }
    }

    pub fn config(&self) -> ProbeConfig {
        self.config
    }

    /// Run the probe with an injectable clock so the fallback decision is
    /// unit-testable without a real GPU.
    pub fn run_with_clock<F, Now>(
        &self,
        hardware_mode: EncoderMode,
        hw_probe: F,
        now: Now,
    ) -> EncoderMode
    where
        F: FnOnce() -> Result<(), CodecError>,
        Now: Fn() -> Instant,
    {
        let started = now();
        match hw_probe() {
            Ok(()) if now().duration_since(started) <= self.config.max_latency => hardware_mode,
            Ok(()) => EncoderMode::SoftwareFast,
            Err(_) => EncoderMode::SoftwareFast,
        }
    }

    /// Convenience wrapper for production use with a real clock.
    pub fn run<F>(&self, hardware_mode: EncoderMode, hw_probe: F) -> EncoderMode
    where
        F: FnOnce() -> Result<(), CodecError>,
    {
        self.run_with_clock(hardware_mode, hw_probe, Instant::now)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn successful_fast_probe_selects_hardware() {
        let probe = EncoderProbe::default_probe();
        let mode = probe.run_with_clock(
            EncoderMode::VideoToolboxHw,
            || Ok(()),
            || Instant::now(),
        );
        assert_eq!(mode, EncoderMode::VideoToolboxHw);
    }

    #[test]
    fn failed_or_slow_probe_falls_back_to_software() {
        let probe = EncoderProbe::default_probe();
        let failed = probe.run_with_clock(
            EncoderMode::VideoToolboxHw,
            || Err(CodecError::HardwareUnavailable("Vega 8".into())),
            Instant::now,
        );
        assert_eq!(failed, EncoderMode::SoftwareFast);

        let slow = EncoderProbe::new(ProbeConfig {
            max_latency: Duration::from_millis(1),
        });
        let started = Instant::now();
        let ticks = std::cell::Cell::new(0);
        let mode = slow.run_with_clock(
            EncoderMode::VaApiHw,
            || Ok(()),
            || {
                let tick = ticks.get();
                ticks.set(tick + 1);
                started + if tick == 0 {
                    Duration::ZERO
                } else {
                    Duration::from_millis(5)
                }
            },
        );
        assert_eq!(mode, EncoderMode::SoftwareFast);
    }

    impl EncoderProbe {
        fn default_probe() -> Self {
            Self::new(ProbeConfig::default())
        }
    }
}
