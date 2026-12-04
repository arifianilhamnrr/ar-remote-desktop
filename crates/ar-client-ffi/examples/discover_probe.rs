//! Manual mDNS probe: `discover_probe` prints hosts found on the LAN.

#[tokio::main]
async fn main() {
    let devices = ar_client_ffi::discover_hosts(1500).await;
    if devices.is_empty() {
        println!("NO HOSTS");
        return;
    }
    for device in devices {
        println!(
            "HOST {} | {} | {}:{}",
            device.name,
            device.os_badge,
            device.addresses.first().map_or("-", String::as_str),
            device.port
        );
    }
}
