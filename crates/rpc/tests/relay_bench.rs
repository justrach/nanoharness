//! Relay measurements over the loopback fake device room ([`support::FakeRelay`]).
//!
//! One host and three client links share the fake relay. The host link is the
//! constrained leg (added delay both ways, a capped uplink), as a host on a slow
//! network is. The bench prints:
//!
//! - small-call round trip on one client while a bulk reply to another client
//!   (or to a client that never reads) crosses the same host relay;
//! - bytes on the wire per small call, on the caller's link and on the host link;
//! - WebSocket frames per idle minute per link, under paused (virtual) time.
//!
//! Ignored by default; nothing leaves 127.0.0.1. Run it with
//! `cargo test -p harness-rpc --test relay_bench -- --ignored --nocapture`
//! (see docs/transport-reliability.md).

mod support;

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use tokio::time::Instant;

use harness_rpc::{
    DeviceLink, HostRelay, HostRelayConfig, RpcClient, RpcError, RpcReply, RpcService, StaticToken,
    device_room_ws_url, methods,
};
use support::{FakeRelay, HOST, LinkShape, Meter, Shape};

const HOST_DELAY: Duration = Duration::from_millis(20);
const HOST_UPLINK_BYTES_PER_SEC: u64 = 1024 * 1024;
const CLIENT_DELAY: Duration = Duration::from_millis(10);
const BULK_BYTES: usize = 2 * 1024 * 1024;
const SMALL_CALLS: usize = 20;
/// The bulk bytes again as image-chunk-sized replies (384 KiB chunks are
/// about 512 KiB as base64 JSON).
const CHUNKS: usize = 4;
/// The bulk bytes again as pieces a split reply would cross the wire in.
const PIECE: usize = 32 * 1024;
const CLIENTS: [&str; 3] = ["bench-a", "bench-b", "bench-c"];

struct BenchService;

#[async_trait]
impl RpcService for BenchService {
    async fn handle(&self, method: &str, params: serde_json::Value) -> Result<RpcReply, RpcError> {
        match method {
            methods::LIST_HARNESSES => Ok(RpcReply::Value(serde_json::json!([]))),
            "Echo" => Ok(RpcReply::Value(params)),
            "Bulk" => {
                let bytes = params["bytes"].as_u64().unwrap_or(0) as usize;
                Ok(RpcReply::Value(serde_json::Value::String(
                    "x".repeat(bytes),
                )))
            }
            other => Err(RpcError::UnknownMethod(other.into())),
        }
    }
}

fn percentile(samples: &mut [Duration], p: f64) -> Duration {
    samples.sort();
    let index = ((samples.len() - 1) as f64 * p).round() as usize;
    samples[index]
}

fn ms(duration: Duration) -> String {
    format!("{:.1}", duration.as_secs_f64() * 1000.0)
}

async fn small_calls(client: &RpcClient) -> Vec<Duration> {
    let mut samples = Vec::with_capacity(SMALL_CALLS);
    for i in 0..SMALL_CALLS {
        let started = Instant::now();
        client
            .call("Echo", serde_json::json!({ "i": i }))
            .await
            .expect("small call");
        samples.push(started.elapsed());
    }
    samples
}

struct Row {
    scenario: &'static str,
    p50: Duration,
    max: Duration,
}

fn row(scenario: &'static str, mut samples: Vec<Duration>) -> Row {
    Row {
        scenario,
        p50: percentile(&mut samples, 0.5),
        max: percentile(&mut samples, 1.0),
    }
}

fn median(mut values: Vec<u64>) -> u64 {
    values.sort();
    values[values.len() / 2]
}

#[tokio::test]
#[ignore = "measurement: run with --ignored --nocapture (docs/transport-reliability.md)"]
async fn relay_bench() {
    let relay = FakeRelay::start().await;
    relay.shape(
        HOST,
        LinkShape {
            up: Shape {
                delay: HOST_DELAY,
                bytes_per_sec: Some(HOST_UPLINK_BYTES_PER_SEC),
                drop_after: None,
            },
            down: Shape {
                delay: HOST_DELAY,
                ..Shape::default()
            },
        },
    );
    for client in CLIENTS {
        relay.shape(client, LinkShape::symmetric(CLIENT_DELAY, None));
    }
    let mut config = HostRelayConfig::new(
        relay.edge_url(),
        "bench-host",
        Arc::new(StaticToken("t".into())),
    );
    config.retry = Duration::from_millis(100);
    let nudge: harness_rpc::NudgeHandler = Arc::new(|_| true);
    let _host = HostRelay::spawn(config, Arc::new(BenchService), nudge);
    relay.wait_host_connected().await;

    let mut links = Vec::new();
    for conn in CLIENTS {
        let url = device_room_ws_url(&relay.edge_url(), "bench-host", "client", Some(conn), "t");
        let link = DeviceLink::connect(&url).await.expect("client link");
        link.client()
            .call(methods::LIST_HARNESSES, serde_json::json!({}))
            .await
            .expect("readiness");
        links.push(link);
    }
    let bulk_caller = links[0].client();
    let small_caller = links[1].client();

    // Round trips: alone, then with a bulk reply crossing the host uplink.
    let mut rows = vec![row(
        "small call, relay otherwise idle",
        small_calls(&small_caller).await,
    )];

    let started = Instant::now();
    let bulk = tokio::spawn({
        let client = bulk_caller.clone();
        async move {
            client
                .call("Bulk", serde_json::json!({ "bytes": BULK_BYTES }))
                .await
                .expect("bulk reply");
            started.elapsed()
        }
    });
    tokio::time::sleep(Duration::from_millis(100)).await;
    rows.push(row(
        "small call, 2 MiB reply to another client in flight",
        small_calls(&small_caller).await,
    ));
    let bulk_elapsed = bulk.await.expect("bulk task");

    // The same 2 MiB as four image-chunk-sized replies, all queued at once.
    let chunks = (0..CHUNKS)
        .map(|_| {
            let client = bulk_caller.clone();
            tokio::spawn(async move {
                client
                    .call("Bulk", serde_json::json!({ "bytes": BULK_BYTES / CHUNKS }))
                    .await
                    .expect("chunk reply");
            })
        })
        .collect::<Vec<_>>();
    tokio::time::sleep(Duration::from_millis(100)).await;
    rows.push(row(
        "small call, four 512 KiB replies to another client queued",
        small_calls(&small_caller).await,
    ));
    for chunk in chunks {
        chunk.await.expect("chunk task");
    }

    // The same 2 MiB as 32 KiB replies: what splitting one large reply into
    // bounded pieces on the wire would give (docs/transport-reliability.md,
    // "Splitting large replies").
    let pieces = (0..BULK_BYTES / PIECE)
        .map(|_| {
            let client = bulk_caller.clone();
            tokio::spawn(async move {
                client
                    .call("Bulk", serde_json::json!({ "bytes": PIECE }))
                    .await
                    .expect("piece reply");
            })
        })
        .collect::<Vec<_>>();
    tokio::time::sleep(Duration::from_millis(100)).await;
    rows.push(row(
        "small call, 64 replies of 32 KiB to another client queued",
        small_calls(&small_caller).await,
    ));
    for piece in pieces {
        piece.await.expect("piece task");
    }

    let mut stuck = relay.non_reading_client("bench-host", "bench-stuck").await;
    stuck
        .request("Bulk", serde_json::json!({ "bytes": BULK_BYTES }))
        .await;
    tokio::time::sleep(Duration::from_millis(100)).await;
    rows.push(row(
        "small call, 2 MiB reply to a client that never reads",
        small_calls(&small_caller).await,
    ));
    // Let the stuck client's reply finish crossing the host uplink.
    tokio::time::sleep(Duration::from_secs(3)).await;

    // Bytes on the wire for one small call: median of single-call windows.
    let mut caller_up = Vec::new();
    let mut caller_down = Vec::new();
    let mut host_up = Vec::new();
    let mut host_down = Vec::new();
    for i in 0..10 {
        let caller_before = relay.meter(CLIENTS[1]);
        let host_before = relay.meter(HOST);
        small_caller
            .call("Echo", serde_json::json!({ "i": i }))
            .await
            .expect("small call");
        // The reply's bytes are metered before the caller sees them.
        let caller = relay.meter(CLIENTS[1]) - caller_before;
        let host = relay.meter(HOST) - host_before;
        caller_up.push(caller.up_bytes);
        caller_down.push(caller.down_bytes);
        host_up.push(host.up_bytes);
        host_down.push(host.down_bytes);
    }
    drop(stuck);

    // Idle: one virtual minute with every link open and nothing to do.
    tokio::time::sleep(Duration::from_millis(200)).await;
    tokio::time::pause();
    let keys = [HOST, CLIENTS[0], CLIENTS[1], CLIENTS[2]];
    let before: Vec<Meter> = keys.iter().map(|key| relay.meter(key)).collect();
    tokio::time::sleep(Duration::from_secs(60)).await;
    let idle: Vec<Meter> = keys
        .iter()
        .zip(before)
        .map(|(key, before)| relay.meter(key) - before)
        .collect();
    tokio::time::resume();
    for link in &links {
        assert!(!link.is_closed(), "an idle link closed during the bench");
    }

    println!();
    println!(
        "relay_bench: loopback fake relay, 1 host + {} client links",
        CLIENTS.len()
    );
    println!(
        "host link +{} ms each way, uplink {} KiB/s; client links +{} ms each way",
        HOST_DELAY.as_millis(),
        HOST_UPLINK_BYTES_PER_SEC / 1024,
        CLIENT_DELAY.as_millis()
    );
    println!();
    println!("| Small-call round trip ({SMALL_CALLS} calls) | p50 ms | max ms |");
    println!("|---|---:|---:|");
    for r in &rows {
        println!("| {} | {} | {} |", r.scenario, ms(r.p50), ms(r.max));
    }
    println!();
    println!("2 MiB bulk reply completed in {} ms", ms(bulk_elapsed));
    println!();
    println!("| Bytes on the wire per small call (median of 10) | up | down |");
    println!("|---|---:|---:|");
    println!(
        "| caller link (client <-> relay) | {} | {} |",
        median(caller_up),
        median(caller_down)
    );
    println!(
        "| host link (host <-> relay) | {} | {} |",
        median(host_up),
        median(host_down)
    );
    println!();
    println!("| WebSocket frames per idle minute (virtual time) | up | down | bytes |");
    println!("|---|---:|---:|---:|");
    for (key, meter) in keys.iter().zip(&idle) {
        println!(
            "| {key} | {} | {} | {} |",
            meter.up_frames,
            meter.down_frames,
            meter.bytes()
        );
    }
}
