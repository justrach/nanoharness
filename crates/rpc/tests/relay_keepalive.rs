//! Relay keepalive cost and dead-link detection through the loopback fake
//! relay ([`support::FakeRelay`]) (docs/transport-reliability.md, "Relay
//! keepalives").
//!
//! Real sockets need the real clock (paused time can jump past a deadline
//! while a frame is still in the kernel), so every relay clock runs ten
//! times faster here: pings every 1 s, the echo deadline 2 s, the silence
//! lease 2.5 s, the host's longest ping gap 1.5 s, the relay's host window
//! 7.5 s. Bounds keep generous slack for scheduling.
//!
//! An idle link must cost fewer frames than one ping and one echo per
//! interval, and every kind of dead link must still be noticed within the
//! same bounds as before.

mod support;

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use tokio::time::Instant;

use harness_rpc::{
    DeviceLink, HostRelay, HostRelayConfig, RpcError, RpcReply, RpcService, StaticToken,
    device_room_ws_url, methods,
};
use support::{Dir, FakeRelay, HOST, LinkShape};

const PING: Duration = Duration::from_secs(1);
const ECHO_DEADLINE: Duration = Duration::from_secs(2);
const SILENCE_LEASE: Duration = Duration::from_millis(2500);
const HOST_PING_MAX_GAP: Duration = Duration::from_millis(1500);
/// `edge/src/device-room.ts` HOST_LIVENESS_MS (75 s), at the same scale.
const RELAY_HOST_WINDOW: Duration = Duration::from_millis(7500);
/// The host's rejoin after a dead session: 250 ms plus up to 2 s of jitter
/// (not scaled).
const REJOIN: Duration = Duration::from_millis(2250);
const SLACK: Duration = Duration::from_secs(1);
const CLIENTS: [&str; 3] = ["keep-a", "keep-b", "keep-c"];

/// Every test in this binary sets the same clocks (they are process-wide).
fn fast_clocks() {
    harness_rpc::device_room::set_client_liveness_for_tests(PING, ECHO_DEADLINE);
    harness_rpc::device_room::set_host_liveness_for_tests(PING, HOST_PING_MAX_GAP, SILENCE_LEASE);
}

struct Service;

#[async_trait]
impl RpcService for Service {
    async fn handle(&self, method: &str, params: serde_json::Value) -> Result<RpcReply, RpcError> {
        match method {
            methods::LIST_HARNESSES => Ok(RpcReply::Value(serde_json::json!([]))),
            "Echo" => Ok(RpcReply::Value(params)),
            other => Err(RpcError::UnknownMethod(other.into())),
        }
    }
}

/// A relay with a host and three echoing client links, settled.
async fn relay_with_links() -> (FakeRelay, HostRelay, Vec<DeviceLink>) {
    fast_clocks();
    let relay = FakeRelay::start().await;
    relay.shape(HOST, LinkShape::default());
    let mut config = HostRelayConfig::new(
        relay.edge_url(),
        "keep-host",
        Arc::new(StaticToken("t".into())),
    );
    config.retry = Duration::from_millis(100);
    let nudge: harness_rpc::NudgeHandler = Arc::new(|_| true);
    let host = HostRelay::spawn(config, Arc::new(Service), nudge);
    relay.wait_host_connected().await;
    let mut links = Vec::new();
    for conn in CLIENTS {
        let url = device_room_ws_url(&relay.edge_url(), "keep-host", "client", Some(conn), "t");
        let link = DeviceLink::connect(&url).await.expect("client link");
        link.client()
            .call(methods::LIST_HARNESSES, serde_json::json!({}))
            .await
            .expect("readiness");
        links.push(link);
    }
    // Let the first echoes answer and the cadence settle.
    tokio::time::sleep(PING * 2).await;
    (relay, host, links)
}

async fn closed_within(link: &DeviceLink, limit: Duration) -> Option<Duration> {
    let started = Instant::now();
    let mut closed = link.closed();
    tokio::time::timeout(limit, async {
        while closed.borrow().is_none() {
            if closed.changed().await.is_err() {
                break;
            }
        }
    })
    .await
    .ok()
    .map(|()| started.elapsed())
}

#[tokio::test]
async fn idle_links_spend_fewer_keepalive_frames() {
    let (relay, _host, links) = relay_with_links().await;
    let keys = [HOST, CLIENTS[0], CLIENTS[1], CLIENTS[2]];
    let before: Vec<_> = keys.iter().map(|key| relay.meter(key)).collect();
    let pings_before = relay.host_pings().len();
    // Six intervals: an idle minute at production clocks.
    tokio::time::sleep(PING * 6).await;
    let idle: Vec<_> = keys
        .iter()
        .zip(before)
        .map(|(key, before)| relay.meter(key) - before)
        .collect();
    let host_pings = relay.host_pings();
    for link in &links {
        assert!(!link.is_closed());
    }
    for (key, meter) in keys.iter().zip(&idle) {
        println!("{key}: {} up, {} down", meter.up_frames, meter.down_frames);
    }
    // Before: a ping and an echo every interval on each client link (12
    // each way in six intervals), and on the host link those echoes plus its
    // own pings (24).
    for client in &idle[1..] {
        assert!(
            client.up_frames <= 7 && client.down_frames <= 7,
            "{client:?}"
        );
    }
    assert!(
        idle[0].up_frames <= 24 && idle[0].down_frames <= 24,
        "{:?}",
        idle[0]
    );
    // The relay judges the host only by its pings: they never stop for
    // longer than the host's maximum gap.
    let pings = &host_pings[pings_before.saturating_sub(1)..];
    assert!(pings.len() >= 3, "the host still pings when busy");
    let worst = pings
        .windows(2)
        .map(|pair| pair[1] - pair[0])
        .max()
        .unwrap_or_default();
    assert!(
        worst <= HOST_PING_MAX_GAP + SLACK && worst < RELAY_HOST_WINDOW,
        "host ping gap {worst:?}"
    );
}

#[tokio::test]
async fn a_dead_client_leg_is_noticed_as_soon_as_before() {
    let (relay, _host, links) = relay_with_links().await;
    // Both directions of one client's link stop moving bytes.
    relay.stall(CLIENTS[0], Dir::Up, Duration::from_secs(3600));
    relay.stall(CLIENTS[0], Dir::Down, Duration::from_secs(3600));
    let took = closed_within(&links[0], Duration::from_secs(20))
        .await
        .expect("the dead link closes");
    // The last proof came at most an echo interval before the stall.
    assert!(took <= ECHO_DEADLINE + SLACK, "closed after {took:?}");
    assert!(!links[1].is_closed() && !links[2].is_closed());
}

#[tokio::test]
async fn a_zombie_host_leg_is_noticed_as_soon_as_before() {
    let (relay, _host, links) = relay_with_links().await;
    // The client's leg to the relay stays healthy; nothing reaches the host.
    relay.set_blackhole_host_bound(true);
    let took = closed_within(&links[0], Duration::from_secs(20))
        .await
        .expect("the zombie link closes");
    assert!(took <= ECHO_DEADLINE + SLACK, "closed after {took:?}");
    assert_eq!(
        links[0].closed().borrow().as_deref(),
        Some("host echo silent")
    );
}

#[tokio::test]
async fn a_dead_host_socket_is_replaced_as_soon_as_before() {
    let (relay, _host, _links) = relay_with_links().await;
    let joins = relay.host_joins();
    relay.stall(HOST, Dir::Up, Duration::from_secs(3600));
    relay.stall(HOST, Dir::Down, Duration::from_secs(3600));
    let started = Instant::now();
    tokio::time::timeout(Duration::from_secs(20), async {
        while relay.host_joins() == joins {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("the host redials");
    let took = started.elapsed();
    // Silence lease, then the fast rejoin.
    assert!(
        took <= SILENCE_LEASE + REJOIN + SLACK,
        "host redialed after {took:?}"
    );
}
