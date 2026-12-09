//! Ad-hoc RPC probe: call or subscribe against a running engine's IPC socket.
//!
//! The engine's IPC socket takes a bearer token: the engine writes it to
//! `<data dir>/ipc-token-<port>`; pass it in `HARNESS_IPC_TOKEN`.
//!
//! Usage:
//!   HARNESS_IPC_TOKEN="$(cat "$HARNESS_DATA_DIR/ipc-token-27801")" \
//!     cargo run -p harness-rpc --example rpc_probe -- ws://127.0.0.1:27801 LocalDevice '{}'
//!   cargo run -p harness-rpc --example rpc_probe -- ws://127.0.0.1:27801 WatchSessions '{}' --stream 3

use harness_rpc::connect_ws_with_bearer;

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [url, method, params, rest @ ..] = args.as_slice() else {
        eprintln!("usage: rpc_probe <ws-url> <method> <params-json> [--stream [n]]");
        std::process::exit(2);
    };
    let params: serde_json::Value = serde_json::from_str(params).expect("params json");
    let token = std::env::var("HARNESS_IPC_TOKEN").ok();
    let client = connect_ws_with_bearer(url, token.as_deref())
        .await
        .expect("connect");
    if rest.first().map(String::as_str) == Some("--stream") {
        let count: usize = rest.get(1).and_then(|n| n.parse().ok()).unwrap_or(1);
        let mut rx = client.subscribe(method, params).await.expect("subscribe");
        for _ in 0..count {
            match tokio::time::timeout(std::time::Duration::from_secs(30), rx.recv()).await {
                Ok(Some(item)) => println!("{item}"),
                Ok(None) => {
                    eprintln!("stream ended");
                    break;
                }
                Err(_) => {
                    eprintln!("timed out");
                    break;
                }
            }
        }
    } else {
        match client.call(method, params).await {
            Ok(value) => println!("{value}"),
            Err(err) => {
                eprintln!("error: {err}");
                std::process::exit(1);
            }
        }
    }
}
