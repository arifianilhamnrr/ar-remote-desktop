use ar_host::{config::HostConfig, default_pairing_bundle, health_report, HostError};
use ar_protocol::config::SessionConfig;
use ar_transport::session::SessionState;
use clap::{Parser, Subcommand};
use std::path::PathBuf;
use tracing_subscriber::EnvFilter;

#[derive(Debug, Parser)]
#[command(name = "ar-host", about = "AR Remote Desktop host daemon (Rust native)")]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Debug, Subcommand)]
enum Command {
    /// Print build/protocol health information as JSON.
    Health,
    /// Generate a one-time QR pairing link and 6-digit PIN.
    Pair {
        #[arg(long)]
        config: Option<PathBuf>,
        #[arg(long, default_value_t = 300)]
        ttl_secs: u64,
    },
    /// Probe the real VideoToolbox hardware encoder (1-frame, 100ms budget).
    ProbeEncoder,
    /// Run the in-process loopback self-test (no network, no GPU required).
    SelfTest,
    /// Start the full host (mDNS + signaling + WebRTC + media).
    Serve {
        #[arg(long)]
        config: Option<PathBuf>,
        /// Optional override for permanent access password (min 4 chars).
        #[arg(long)]
        password: Option<String>,
    },
}

#[tokio::main]
async fn main() -> Result<(), HostError> {
    tracing_subscriber::fmt()
        .with_env_filter(EnvFilter::from_default_env())
        .with_target(false)
        .init();

    let cli = Cli::parse();
    match cli.command {
        Command::Health => {
            println!("{}", serde_json::to_string_pretty(&health_report()).unwrap());
        }
        Command::Pair { config, ttl_secs } => {
            let mut cfg = match config {
                Some(path) => HostConfig::load(&path)?,
                None => HostConfig::default(),
            };
            cfg.pairing_ttl_ms = ttl_secs.saturating_mul(1000);
            let bundle = default_pairing_bundle(&cfg);
            println!("{}", bundle.ascii_card(&cfg.host_name));
        }
        Command::ProbeEncoder => {
            use ar_protocol::EncoderMode;
            #[cfg(target_os = "macos")]
            let mode = match ar_codec::probe_with_timing(
                1280,
                720,
                std::time::Duration::from_millis(100),
            ) {
                Ok(elapsed) => {
                    println!("[probe] VT-HW ready in {}ms", elapsed.as_millis());
                    EncoderMode::VideoToolboxHw
                }
                Err(error) => {
                    println!("[probe] VT-HW unavailable: {error}");
                    EncoderMode::SoftwareFast
                }
            };
            #[cfg(not(target_os = "macos"))]
            let mode = {
                println!("[probe] using cross-platform OpenH264 low-latency encoder");
                EncoderMode::SoftwareFast
            };
            println!("ENCODER: {}", mode.badge());
        }
        Command::SelfTest => {
            use ar_transport::MediaTransport;
            let mut transport = ar_transport::LoopbackTransport::new(4);
            let mut state = SessionState::Idle;
            state.transition(SessionState::Pairing)?;
            state.transition(SessionState::Signaling)?;
            transport.connect(&SessionConfig::software_budget())?;
            state.transition(SessionState::Connected)?;
            transport.push_telemetry(ar_protocol::Telemetry {
                capture_fps: 30.0,
                encode_fps: 30.0,
                encoder_mode: ar_protocol::EncoderMode::SoftwareFast,
                ..ar_protocol::Telemetry::default()
            })?;
            println!("state: {state:?}");
            println!("telemetry: {:?}", transport.latest_telemetry());
            state.transition(SessionState::Disconnected)?;
            transport.disconnect();
            println!("self-test OK (WebRTC/capture backends not exercised)");
        }
        Command::Serve { config, password } => {
            let mut cfg = match config {
                Some(path) => HostConfig::load(&path)?,
                None => HostConfig::load_or_default(),
            };
            if let Some(pw) = password {
                cfg.access_password = if pw.trim().is_empty() { None } else { Some(pw) };
            }
            ar_host::run(cfg).await?;
        }
    }
    Ok(())
}
