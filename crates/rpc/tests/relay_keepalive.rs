//! Relay keepalive cost and dead-link detection, under paused (virtual) time
//! through the loopback fake relay ([`support::FakeRelay`]) with production
//! clocks (docs/transport-reliability.md, "Relay keepalives").
//!
//! An idle link must cost fewer frames than one ping and one echo every
//! 10 s, and every kind of dead link must still be noticed within the same
//! bounds as before: the client's echo deadline (20 s after the last proof
//! from the host), the transport's silence lease (25 s), and the relay's
//! host-liveness window (75 s, fed only by the host's pings).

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

/// `device_room.rs` ECHO_DEADLINE and SILENCE_LEASE.
const ECHO_DEADLINE: Duration = Duration::from_secs(20);
const SILENCE_LEASE: Duration = Duration::from_secs(25);
/// The relay stops routing to a host whose pings stop this long
/// (`edge/src/device-room.ts` HOST_LIVENESS_MS); built for 30 s pings.
const HOST_PING_GAP_LIMIT: Duration = Duration::from_secs(30);
const CLIENTS: [&str; 3] = ["keep-a", "keep-b", "keep-c"];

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
    let relay = FakeRelay::start().await;
    relay.shape(HOST, LinkShape::symmetric(Duration::from_millis(20), None));
    for client in CLIENTS {
        relay.shape(
            client,
            LinkShape::symmetric(Duration::from_millis(10), None),
        );
    }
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
    // Let the first echoes answer before time stops.
    tokio::time::sleep(Duration::from_millis(200)).await;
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
    tokio::time::pause();
    let keys = [HOST, CLIENTS[0], CLIENTS[1], CLIENTS[2]];
    let before: Vec<_> = keys.iter().map(|key| relay.meter(key)).collect();
    let pings_before = relay.host_pings().len();
    tokio::time::sleep(Duration::from_secs(60)).await;
    let idle: Vec<_> = keys
        .iter()
        .zip(before)
        .map(|(key, before)| relay.meter(key) - before)
        .collect();
    let host_pings = relay.host_pings();
    tokio::time::resume();
    for link in &links {
        assert!(!link.is_closed());
    }
    for (key, meter) in keys.iter().zip(&idle) {
        println!("{key}: {} up, {} down", meter.up_frames, meter.down_frames);
    }
    // Before: a ping and an echo every 10 s on each client link (12 each
    // way), and on the host link those echoes plus its own pings (24).
    for client in &idle[1..] {
        assert!(
            client.up_frames <= 7 && client.down_frames <= 7,
            "{client:?}"
        );
    }
    assert!(
        idle[0].up_frames <= 21 && idle[0].down_frames <= 21,
        "{:?}",
        idle[0]
    );
    // The relay judges the host only by its pings: they never stop for
    // longer than the window they were sized for.
    let pings = &host_pings[pings_before.saturating_sub(1)..];
    assert!(pings.len() >= 2, "the host still pings when busy");
    let worst = pings
        .windows(2)
        .map(|pair| pair[1] - pair[0])
        .max()
        .unwrap_or_default();
    assert!(
        worst <= HOST_PING_GAP_LIMIT + Duration::from_secs(1),
        "host ping gap {worst:?}"
    );
}

#[tokio::test]
async fn a_dead_client_leg_is_noticed_as_soon_as_before() {
    let (relay, _host, links) = relay_with_links().await;
    tokio::time::pause();
    // Both directions of one client's link stop moving bytes.
    relay.stall(CLIENTS[0], Dir::Up, Duration::from_secs(3600));
    relay.stall(CLIENTS[0], Dir::Down, Duration::from_secs(3600));
    let took = closed_within(&links[0], Duration::from_secs(120))
        .await
        .expect("the dead link closes");
    tokio::time::resume();
    // The last proof came at most an echo interval before the stall.
    assert!(
        took <= ECHO_DEADLINE + Duration::from_secs(1),
        "closed after {took:?}"
    );
    assert!(!links[1].is_closed() && !links[2].is_closed());
}

#[tokio::test]
async fn a_zombie_host_leg_is_noticed_as_soon_as_before() {
    let (relay, _host, links) = relay_with_links().await;
    tokio::time::pause();
    // The client's leg to the relay stays healthy; nothing reaches the host.
    relay.set_blackhole_host_bound(true);
    let took = closed_within(&links[0], Duration::from_secs(120))
        .await
        .expect("the zombie link closes");
    tokio::time::resume();
    assert!(
        took <= ECHO_DEADLINE + Duration::from_secs(1),
        "closed after {took:?}"
    );
    assert_eq!(
        links[0].closed().borrow().as_deref(),
        Some("host echo silent")
    );
}

#[tokio::test]
async fn a_dead_host_socket_is_replaced_as_soon_as_before() {
    let (relay, _host, _links) = relay_with_links().await;
    tokio::time::pause();
    let joins = relay.host_joins();
    relay.stall(HOST, Dir::Up, Duration::from_secs(3600));
    relay.stall(HOST, Dir::Down, Duration::from_secs(3600));
    let started = Instant::now();
    tokio::time::timeout(Duration::from_secs(120), async {
        while relay.host_joins() == joins {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    })
    .await
    .expect("the host redials");
    let took = started.elapsed();
    tokio::time::resume();
    // Silence lease, then the fast rejoin (250 ms plus up to 2 s of jitter).
    assert!(
        took <= SILENCE_LEASE + Duration::from_secs(3),
        "host redialed after {took:?}"
    );
}
