//! Manual end-to-end probe: `pair_probe <arremote://...> <6-digit PIN>`.
//! Digunakan untuk memverifikasi `ar-host serve` + client pairing tanpa UI.

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() != 3 {
        eprintln!("usage: pair_probe <uri> <pin>");
        std::process::exit(2);
    }
    match ar_client_ffi::pair_with_host(args[1].clone(), args[2].clone(), "probe-key".into()).await {
        Ok(result) => println!("PAIRED accepted={} token={:?}", result.accepted, result.session_token),
        Err(error) => {
            eprintln!("PAIR ERROR: {error}");
            std::process::exit(1);
        }
    }
}
