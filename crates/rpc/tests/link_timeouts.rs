//! A forwarded unary call that times out must not take its device link down
//! with it, and its dial must count against its deadline.
//!
//! Runs over the loopback fake relay ([`support::FakeRelay`]) with the client
//! link's liveness clocks compressed (process-wide, so these tests live in
//! their own binary and all use the same values).

mod support;

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use futures::StreamExt;
use tokio::time::Instant;

use harness_rpc::{
    HostRelay, HostRelayConfig, LinkCache, LinkCacheConfig, RpcError, RpcReply, RpcService,
    StaticToken, methods,
};
use support::FakeRelay;

const PING: Duration = Duration::from_millis(100);
const ECHO_DEADLINE: Duration = Duration::from_millis(600);
const CALL_DEADLINE: Duration = Duration::from_millis(300);

struct Service;

#[async_trait]
impl RpcService for Service {
    async fn handle(&self, method: &str, params: serde_json::Value) -> Result<RpcReply, RpcError> {
        match method {
            methods::LIST_HARNESSES => Ok(RpcReply::Value(serde_json::json!([]))),
            "Echo" => Ok(RpcReply::Value(params)),
            // A call the host never answers in time (slow work, a lost reply).
            "Hold" => std::future::pending().await,
            "Ticks" => Ok(RpcReply::Stream(
                futures::stream::unfold(0u64, |n| async move {
                    tokio::time::sleep(Duration::from_millis(20)).await;
                    Some((serde_json::json!(n), n + 1))
                })
                .boxed(),
            )),
            other => Err(RpcError::UnknownMethod(other.into())),
        }
    }
}

async fn host(relay: &FakeRelay) -> HostRelay {
    harness_rpc::device_room::set_client_liveness_for_tests(PING, ECHO_DEADLINE);
    let mut config =
        HostRelayConfig::new(relay.edge_url(), "dev-a", Arc::new(StaticToken("t".into())));
    config.retry = Duration::from_millis(100);
    let nudge: harness_rpc::NudgeHandler = Arc::new(|_| true);
    let host = HostRelay::spawn(config, Arc::new(Service), nudge);
    relay.wait_host_connected().await;
    host
}

fn cache(relay: &FakeRelay) -> Arc<LinkCache> {
    let mut config = LinkCacheConfig::new(relay.edge_url(), Arc::new(StaticToken("t".into())));
    config.cooldown_base = Duration::from_millis(100);
    config.cooldown_max = Duration::from_millis(400);
    config.probe_timeout = Duration::from_millis(1_500);
    LinkCache::new(config)
}

fn is_timeout(error: &RpcError) -> bool {
    matches!(error, RpcError::Transport(message) if message.starts_with("no reply from device"))
}

#[tokio::test(flavor = "multi_thread")]
async fn a_timed_out_call_keeps_a_healthy_link_and_its_streams() {
    let relay = FakeRelay::start().await;
    let _host = host(&relay).await;
    let links = cache(&relay);

    let client = links.client("dev-a").await.expect("dial");
    let mut ticks = client
        .subscribe_scoped("Ticks", serde_json::json!({}))
        .await
        .expect("stream opens");
    tokio::time::timeout(Duration::from_secs(2), ticks.recv())
        .await
        .expect("first tick")
        .expect("stream open");

    let error = links
        .call("dev-a", "Hold", serde_json::json!({}), CALL_DEADLINE)
        .await
        .expect_err("the held call times out");
    assert!(is_timeout(&error), "got: {error}");

    // Past the liveness check the timeout started: the healthy link stays,
    // so the stream keeps delivering fresh items.
    tokio::time::sleep(ECHO_DEADLINE * 2).await;
    // Drop what queued meanwhile; only items sent from now on count.
    while let Ok(Some(_)) = tokio::time::timeout(Duration::ZERO, ticks.recv()).await {}
    for _ in 0..3 {
        tokio::time::timeout(Duration::from_secs(2), ticks.recv())
            .await
            .expect("the stream kept delivering after the timeout")
            .expect("the stream was closed by the timeout");
    }
    let echoed = links
        .call(
            "dev-a",
            "Echo",
            serde_json::json!({ "after": "timeout" }),
            Duration::from_secs(5),
        )
        .await
        .expect("a later call succeeds");
    assert_eq!(echoed["after"], "timeout");
    assert_eq!(relay.client_joins(), 1, "the link was not redialled");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_dead_link_is_still_dropped_and_redialled_after_a_timeout() {
    let relay = FakeRelay::start().await;
    // A host that never echoes: only the timed-out call's check can rule
    // the link dead (the link's own echo deadline never arms).
    relay.set_drop_echo(true);
    let _host = host(&relay).await;
    let links = cache(&relay);
    links.client("dev-a").await.expect("dial");
    assert_eq!(relay.client_joins(), 1);

    // The relay keeps the socket up but nothing reaches the host.
    relay.set_blackhole_host_bound(true);
    let error = links
        .call("dev-a", "Echo", serde_json::json!({}), CALL_DEADLINE)
        .await
        .expect_err("a dead link times out");
    assert!(is_timeout(&error), "got: {error}");
    tokio::time::sleep(ECHO_DEADLINE * 2).await;

    // The path comes back. Had the dead link stayed cached, this call would
    // ride it; it must redial instead.
    relay.set_blackhole_host_bound(false);
    let echoed = links
        .call(
            "dev-a",
            "Echo",
            serde_json::json!({ "after": "redial" }),
            Duration::from_secs(5),
        )
        .await
        .expect("the redialled link answers");
    assert_eq!(echoed["after"], "redial");
    assert_eq!(relay.client_joins(), 2, "the dead link was redialled");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_dial_counts_against_the_call_deadline() {
    let relay = FakeRelay::start().await;
    let _host = host(&relay).await;
    let links = cache(&relay);
    // Every dial's readiness probe goes unanswered: three attempts of 1.5 s
    // each, plus the spacing between them.
    relay.set_blackhole_host_bound(true);
    let started = Instant::now();
    let error = links
        .call("dev-a", "Echo", serde_json::json!({}), CALL_DEADLINE)
        .await
        .expect_err("no host answers");
    let elapsed = started.elapsed();
    assert!(is_timeout(&error), "got: {error}");
    assert!(
        elapsed < CALL_DEADLINE + Duration::from_millis(700),
        "a {CALL_DEADLINE:?} call took {elapsed:?}"
    );
}
