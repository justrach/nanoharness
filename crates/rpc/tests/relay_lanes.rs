//! Head-of-line blocking on the host relay's uplink, measured as a shape:
//! a small reply against bulk replies queued ahead of it on the same host
//! socket (docs/transport-reliability.md, "Relay scheduling").
//!
//! Real sockets through the loopback fake relay ([`support::FakeRelay`]) with
//! the host uplink capped, so the times are real-clock; the assertion is a
//! generous ratio, not a margin.

mod support;

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use tokio::time::Instant;

use harness_rpc::{
    DeviceLink, HostRelay, HostRelayConfig, RpcError, RpcReply, RpcService, StaticToken,
    device_room_ws_url, methods,
};
use support::{FakeRelay, HOST, LinkShape, Shape};

const UPLINK: u64 = 1024 * 1024;
/// About one workspace image chunk (384 KiB, base64 in JSON).
const CHUNK: usize = 512 * 1024;
const QUEUED: usize = 4;

struct Service;

#[async_trait]
impl RpcService for Service {
    async fn handle(&self, method: &str, params: serde_json::Value) -> Result<RpcReply, RpcError> {
        match method {
            methods::LIST_HARNESSES => Ok(RpcReply::Value(serde_json::json!([]))),
            "Echo" => Ok(RpcReply::Value(params)),
            "Bulk" => Ok(RpcReply::Value(serde_json::Value::String(
                "x".repeat(params["bytes"].as_u64().unwrap_or(0) as usize),
            ))),
            other => Err(RpcError::UnknownMethod(other.into())),
        }
    }
}

async fn link(relay: &FakeRelay, conn: &str) -> DeviceLink {
    let url = device_room_ws_url(&relay.edge_url(), "lanes-host", "client", Some(conn), "t");
    let link = DeviceLink::connect(&url).await.expect("client link");
    link.client()
        .call(methods::LIST_HARNESSES, serde_json::json!({}))
        .await
        .expect("readiness");
    link
}

#[tokio::test]
async fn a_small_reply_does_not_wait_behind_bulk_replies_queued_ahead_of_it() {
    let relay = FakeRelay::start().await;
    relay.shape(
        HOST,
        LinkShape {
            up: Shape {
                delay: Duration::from_millis(20),
                bytes_per_sec: Some(UPLINK),
                drop_after: None,
            },
            down: Shape {
                delay: Duration::from_millis(20),
                ..Shape::default()
            },
        },
    );
    let mut config = HostRelayConfig::new(
        relay.edge_url(),
        "lanes-host",
        Arc::new(StaticToken("t".into())),
    );
    config.retry = Duration::from_millis(100);
    let nudge: harness_rpc::NudgeHandler = Arc::new(|_| true);
    let _host = HostRelay::spawn(config, Arc::new(Service), nudge);
    relay.wait_host_connected().await;
    let bulk_link = link(&relay, "lanes-bulk").await;
    let small_link = link(&relay, "lanes-small").await;

    // Four chunk-sized replies to one client, all queued at the host at once
    // (2 MiB: about two seconds of uplink).
    let started = Instant::now();
    let bulk = (0..QUEUED)
        .map(|_| {
            let client = bulk_link.client();
            tokio::spawn(async move {
                client
                    .call("Bulk", serde_json::json!({ "bytes": CHUNK }))
                    .await
                    .expect("bulk reply");
            })
        })
        .collect::<Vec<_>>();
    tokio::time::sleep(Duration::from_millis(100)).await;

    let asked = Instant::now();
    small_link
        .client()
        .call("Echo", serde_json::json!({ "i": 1 }))
        .await
        .expect("small call");
    let small = asked.elapsed();
    for task in bulk {
        task.await.expect("bulk task");
    }
    let all_bulk = started.elapsed();

    // A single FIFO puts the small reply behind every queued chunk, so it
    // lands with the last of them (small ≈ all_bulk). With lanes it waits
    // only for the chunk already on the wire (about a quarter).
    assert!(
        small * 2 < all_bulk,
        "small call took {small:?} while {QUEUED} queued chunks took {all_bulk:?}"
    );
}
