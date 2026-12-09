//! Device-room relay transport (ARCHITECTURE §1, feature-inventory §3.7): the byte-frame
//! codec spoken by the edge `DeviceRoom` DO, the **host relay** (this device serving its
//! full RPC surface through the relay), and the **client link** (dialing another device's
//! relay and speaking ordinary [`RpcClient`] RPC over it).
//!
//! Frame encoding (must stay byte-identical to `edge/src/device-room.ts`):
//! `uleb128(header_len) ‖ UTF-8 JSON header ‖ payload`, header `{s, k, to?, from?}`.
//! - client → DO: the DO stamps `from = connId` and forwards to the host socket;
//! - host → DO: must carry `to = connId`; the DO strips routing keys and delivers;
//! - relay control frames use kind [`RELAY_KIND`] with payload `{"error": code}` —
//!   codes `host_offline`, `host_closed`, `client_gone`, `client_closed`;
//! - nudge frames use kind [`NUDGE_KIND`] with payload `{"chatId": …}`.
//!
//! The RPC path multiplexes NOTHING new: each distinct client `connId` becomes a virtual
//! string-frame connection feeding the existing [`serve_connection`] seam, so every RPC
//! handler works through the relay untouched (the port of harness's `device-room-host.ts`).

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, oneshot, watch};
use tokio_tungstenite::tungstenite::Message as WsMessage;

use crate::client::DirectControlPeer;
use crate::relay_outbox::{HostOutbox, OutboxReader, StreamKey};
use crate::{DirectControlSigner, RpcClient, RpcError, RpcService, serve_connection};
use harness_sync::socket::KEEPALIVE_CHECKS;

/// Relay-emitted control frames. MUST byte-match the DO's `RELAY_KIND` (yes, it has a
/// leading space — clients compare with equality; a mismatch makes host_offline invisible).
pub const RELAY_KIND: &str = " relay";
/// Durable command nudge frames (§7 cold-chat delivery): payload `{chatId}`.
pub const NUDGE_KIND: &str = "nudge";
/// The RPC stream over the relay: both `s` (stream id) and `k` (kind) are `"rpc"`.
pub const RPC_KIND: &str = "rpc";

/// Relay error codes (payload `{"error": code}` on [`RELAY_KIND`] frames).
pub const HOST_OFFLINE: &str = "host_offline";
pub const HOST_CLOSED: &str = "host_closed";
pub const CLIENT_GONE: &str = "client_gone";
pub const CLIENT_CLOSED: &str = "client_closed";

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Text `"ping"` keepalive — answered by the DO's hibernation-safe auto-response
/// pair (`edge/src/device-room.ts`) without waking it.
///
/// 10s, not 30: a laptop's uplink (corporate proxy, VPN split-tunnel extension,
/// consumer NAT) can reap an idle flow well inside a minute, and a keepalive
/// that races the reaper loses. The frame is 4 bytes and never wakes the DO, so
/// the only cost of shortening the interval is that the host stays reachable —
/// and a tight interval is what lets the silence lease below stay short.
const PING_INTERVAL: Duration = Duration::from_secs(10);
/// Pings are adaptive ([`harness_sync::socket::Keepalive`]): inbound traffic
/// within an interval already proves the socket, so a ping goes only when
/// nothing has arrived for one, and an idle socket still pings about every
/// 10 s. But the relay reads a HOST's liveness only from the timestamp its
/// pings' auto-responses stamp (`HOST_LIVENESS_MS`, 75 s) and sends none of
/// its own, so a host pings at least this often however busy it is. No text
/// ping can go out while one fragmented message is on the wire; the pump
/// pings right before such a message instead, so a send of up to about
/// 70 s keeps the host routable (longer needs the reply pieces designed in
/// docs/transport-reliability.md).
const HOST_PING_MAX_GAP: Duration = Duration::from_secs(15);
/// A client's pings only keep its own socket and NAT flow alive; nothing
/// judges a client by them, and they stop once the host echoes.
const CLIENT_PING_MAX_GAP: Duration = Duration::from_secs(30);
/// Silence lease: every ping elicits an auto-pong (and on a client link to
/// an echoing host, every echo its answer), and neither is skipped unless
/// something else arrived, so a healthy socket sees inbound traffic at least
/// once per `PING_INTERVAL`. No inbound frame for a
/// couple of intervals plus grace = dead socket (half-open TCP after NAT
/// timeout or sleep/wake) — drop it and reconnect instead of waiting on a TCP
/// write error. 25s tolerates one lost pong (pings at +10/+20) before ruling
/// the socket dead; the old 40s left sends wedged for most of a minute after
/// an unnoticed drop. Must stay well under the relay's own host-liveness
/// window (`HOST_LIVENESS_MS`, edge/src/device-room.ts) so a host replaces
/// its dead socket before the relay gives up on the device.
const SILENCE_LEASE: Duration = Duration::from_secs(25);
/// App-level end-to-end liveness for the CLIENT link. The transport lease
/// above proves only the client↔edge leg — the DO's auto-pong answers from
/// the edge, so a link whose edge↔host leg is dead still looks healthy and
/// retries frames into the void indefinitely (2026-08-19 incident: a peer
/// link sat dead for 6 minutes until an unrelated token refresh cycled the
/// host session). The client rides an `echo` frame on every keepalive; the
/// HOST echoes it back. Silence past this deadline on a link that HAS echoed
/// before = zombie relay path → drop and redial. Feature-detected: a link
/// that never echoed (old host) keeps the transport-lease-only behavior, and
/// inbound RPC frames count as echoes (end-to-end proof either way).
const ECHO_KIND: &str = "echo";
const ECHO_DEADLINE: Duration = Duration::from_secs(20);

// Test seam: the consts above stay the production truth; integration tests
// compress the client-link clocks so the zombie-path regression runs in
// milliseconds instead of tens of seconds. Process-wide, test-only.
static CLIENT_PING_MS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static CLIENT_ECHO_DEADLINE_MS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

#[doc(hidden)]
pub fn set_client_liveness_for_tests(ping: Duration, echo_deadline: Duration) {
    CLIENT_PING_MS.store(ping.as_millis() as u64, Ordering::Relaxed);
    CLIENT_ECHO_DEADLINE_MS.store(echo_deadline.as_millis() as u64, Ordering::Relaxed);
}

fn client_ping_interval() -> Duration {
    match CLIENT_PING_MS.load(Ordering::Relaxed) {
        0 => PING_INTERVAL,
        ms => Duration::from_millis(ms),
    }
}

fn client_echo_deadline() -> Duration {
    match CLIENT_ECHO_DEADLINE_MS.load(Ordering::Relaxed) {
        0 => ECHO_DEADLINE,
        ms => Duration::from_millis(ms),
    }
}

// Host-side and lease clocks, compressed the same way for tests that run
// real sockets on the real clock (crates/rpc/tests/relay_keepalive.rs).
static HOST_PING_MS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static HOST_PING_MAX_GAP_MS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
static SILENCE_LEASE_MS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

#[doc(hidden)]
pub fn set_host_liveness_for_tests(ping: Duration, max_gap: Duration, lease: Duration) {
    HOST_PING_MS.store(ping.as_millis() as u64, Ordering::Relaxed);
    HOST_PING_MAX_GAP_MS.store(max_gap.as_millis() as u64, Ordering::Relaxed);
    SILENCE_LEASE_MS.store(lease.as_millis() as u64, Ordering::Relaxed);
}

fn test_clock(value: &std::sync::atomic::AtomicU64, production: Duration) -> Duration {
    match value.load(Ordering::Relaxed) {
        0 => production,
        ms => Duration::from_millis(ms),
    }
}

fn silence_lease() -> Duration {
    test_clock(&SILENCE_LEASE_MS, SILENCE_LEASE)
}

/// The host socket's keepalive (see [`HOST_PING_MAX_GAP`]).
pub(crate) fn host_keepalive() -> harness_sync::socket::Keepalive {
    harness_sync::socket::Keepalive {
        interval: test_clock(&HOST_PING_MS, PING_INTERVAL),
        max_gap: Some(test_clock(&HOST_PING_MAX_GAP_MS, HOST_PING_MAX_GAP)),
        off: None,
    }
}

// ---------------------------------------------------------------------------
// Frame codec
// ---------------------------------------------------------------------------

/// The JSON frame header. Field order matters for byte-parity with the TS encoder
/// (`JSON.stringify` of `{s, k, to?, from?}`); absent routing keys are omitted, not null.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeviceFrameHeader {
    /// Stream id, unique per (connId, logical stream).
    pub s: String,
    /// Stream kind: `"rpc"` | `"term"` | … — opaque to the relay.
    pub k: String,
    /// Routing: host → client target.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    /// Routing: client → host origin (stamped by the relay).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
}

impl DeviceFrameHeader {
    pub fn new(s: impl Into<String>, k: impl Into<String>) -> Self {
        Self {
            s: s.into(),
            k: k.into(),
            to: None,
            from: None,
        }
    }

    pub fn with_to(mut self, conn_id: impl Into<String>) -> Self {
        self.to = Some(conn_id.into());
        self
    }
}

/// Encode `uleb128(header_len) ‖ header JSON ‖ payload`.
pub fn encode_device_frame(
    header: &DeviceFrameHeader,
    payload: &[u8],
) -> Result<Vec<u8>, RpcError> {
    let json = serde_json::to_vec(header)
        .map_err(|e| RpcError::Transport(format!("encode frame header: {e}")))?;
    let mut out = Vec::with_capacity(json.len() + payload.len() + 5);
    let mut n = json.len();
    loop {
        let mut byte = (n & 0x7f) as u8;
        n >>= 7;
        if n != 0 {
            byte |= 0x80;
        }
        out.push(byte);
        if n == 0 {
            break;
        }
    }
    out.extend_from_slice(&json);
    out.extend_from_slice(payload);
    Ok(out)
}

/// Decode a device frame; the payload is the remainder after the JSON header.
pub fn decode_device_frame(bytes: &[u8]) -> Result<(DeviceFrameHeader, Vec<u8>), RpcError> {
    let bad = |m: &str| RpcError::Transport(format!("device frame: {m}"));
    let mut offset = 0usize;
    let mut len: usize = 0;
    let mut shift = 0u32;
    loop {
        let byte = *bytes.get(offset).ok_or_else(|| bad("truncated uleb128"))?;
        offset += 1;
        if shift >= 32 {
            return Err(bad("uleb128 overflow"));
        }
        len |= ((byte & 0x7f) as usize) << shift;
        if byte & 0x80 == 0 {
            break;
        }
        shift += 7;
    }
    let header_end = offset
        .checked_add(len)
        .ok_or_else(|| bad("header length overflow"))?;
    let header_bytes = bytes
        .get(offset..header_end)
        .ok_or_else(|| bad("truncated header"))?;
    let header: DeviceFrameHeader =
        serde_json::from_slice(header_bytes).map_err(|e| bad(&format!("bad header JSON: {e}")))?;
    Ok((header, bytes[header_end..].to_vec()))
}

/// Extract the error code from a relay control payload (`{"error": code}`).
pub fn relay_error_code(payload: &[u8]) -> Option<String> {
    #[derive(Deserialize)]
    struct RelayError {
        error: String,
    }
    serde_json::from_slice::<RelayError>(payload)
        .ok()
        .map(|e| e.error)
}

/// Build the device-room WebSocket URL from the http(s) edge base URL.
pub fn device_room_ws_url(
    edge_url: &str,
    device_id: &str,
    role: &str,
    conn_id: Option<&str>,
    token: &str,
) -> String {
    let ws_base = edge_url.replacen("http", "ws", 1);
    let ws_base = ws_base.trim_end_matches('/');
    let conn = conn_id.map(|c| format!("&connId={c}")).unwrap_or_default();
    format!("{ws_base}/device/{device_id}/ws?role={role}{conn}&token={token}")
}

// ---------------------------------------------------------------------------
// Token source — the auth seam
// ---------------------------------------------------------------------------

/// A temporarily unreachable token service does not revoke an existing session.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum TokenError {
    #[error("signed out")]
    SignedOut,
    #[error("access token temporarily unavailable: {0}")]
    TemporarilyUnavailable(String),
}

impl From<TokenError> for harness_sync::SyncError {
    fn from(error: TokenError) -> Self {
        match error {
            TokenError::SignedOut => Self::Auth("signed out".into()),
            TokenError::TemporarilyUnavailable(reason) => Self::TemporarilyUnavailable(reason),
        }
    }
}

/// Fresh-bearer provider, consulted on every dial. Only `SignedOut` may tear
/// down authenticated sockets; temporary failures keep their supervisors alive.
#[async_trait]
pub trait TokenSource: Send + Sync + 'static {
    async fn token(&self) -> Result<String, TokenError>;

    /// Changes whenever credentials become available or are replaced. Long-lived
    /// supervisors use this to retry immediately instead of waiting for backoff.
    fn subscribe(&self) -> Option<tokio::sync::watch::Receiver<u64>> {
        None
    }
}

async fn token_changed(changes: &mut Option<tokio::sync::watch::Receiver<u64>>) {
    match changes {
        Some(changes) => {
            let _ = changes.changed().await;
        }
        None => std::future::pending::<()>().await,
    }
}

/// A fixed token (dev mode / tests).
pub struct StaticToken(pub String);

#[async_trait]
impl TokenSource for StaticToken {
    async fn token(&self) -> Result<String, TokenError> {
        Ok(self.0.clone())
    }
}

// ---------------------------------------------------------------------------
// Host relay
// ---------------------------------------------------------------------------

/// Called with the chat id of every nudge frame ("this chat's doc has pending commands —
/// open it and drain"); the engine warms/opens the chat doc.
pub type NudgeHandler = Arc<dyn Fn(String) -> bool + Send + Sync>;

pub struct HostRelayConfig {
    /// Edge base URL (`http(s)://…`; rewritten to `ws(s)` for the socket).
    pub edge_url: String,
    pub device_id: String,
    pub token: Arc<dyn TokenSource>,
    /// Reconnect delay after a session ends (a small jitter is added).
    pub retry: Duration,
}

impl HostRelayConfig {
    pub fn new(
        edge_url: impl Into<String>,
        device_id: impl Into<String>,
        token: Arc<dyn TokenSource>,
    ) -> Self {
        Self {
            edge_url: edge_url.into(),
            device_id: device_id.into(),
            token,
            retry: Duration::from_secs(5),
        }
    }
}

/// The host end of the relay: one outbound WebSocket to our own DeviceRoom DO, serving
/// `service` to every client conn through virtual string-frame connections. Immortal
/// supervisor: quiet while signed out, reconnects with backoff when the socket drops
/// (including the 4409 "superseded by new host connection" close — the newest host wins,
/// so the superseded process backs off and retries, mirroring harness's DeviceRoomHost).
pub struct HostRelay {
    task: tokio::task::JoinHandle<()>,
}

impl HostRelay {
    pub fn spawn(
        config: HostRelayConfig,
        service: Arc<dyn RpcService>,
        on_nudge: NudgeHandler,
    ) -> Self {
        let task = tokio::spawn(async move {
            let mut wake = harness_sync::wake::subscribe();
            let mut online = harness_sync::wake::subscribe_online();
            let mut token_changes = config.token.subscribe();
            // Fast-rejoin bookkeeping: the edge DO periodically ends healthy
            // host sessions (hibernation/deploys). Every second the host is
            // away, client dials bounce with "readiness check failed" (user
            // report) — so a session that ENDED CLEANLY after a healthy
            // stretch rejoins near-instantly, and only rapid consecutive
            // failures walk the backoff.
            let mut delay = HOST_REJOIN_MIN;
            loop {
                match config.token.token().await {
                    Ok(token) => {
                        let url = device_room_ws_url(
                            &config.edge_url,
                            &config.device_id,
                            "host",
                            None,
                            &token,
                        );
                        let url = format!("{url}&nudgeAck=1");
                        let started = tokio::time::Instant::now();
                        let outcome = {
                            let session = host_session(&url, &service, &on_nudge);
                            tokio::pin!(session);
                            loop {
                                tokio::select! {
                                    outcome = &mut session => break outcome,
                                    _ = token_changed(&mut token_changes) => {
                                        // Token rotations keep a healthy socket alive. Sign-out is
                                        // different: dropping the session closes the authenticated
                                        // socket and every virtual RPC connection immediately.
                                        if matches!(config.token.token().await, Err(TokenError::SignedOut)) {
                                            tracing::info!(
                                                "device-room: credentials removed; closing host session"
                                            );
                                            break Ok(());
                                        }
                                    }
                                }
                            }
                        };
                        let healthy = started.elapsed() >= HOST_HEALTHY_SESSION;
                        match outcome {
                            Ok(()) => {
                                tracing::info!("device-room: host session ended; reconnecting");
                                delay = HOST_REJOIN_MIN;
                            }
                            Err(err) => {
                                tracing::warn!(error = %err, "device-room: host session failed");
                                delay = if healthy {
                                    HOST_REJOIN_MIN
                                } else {
                                    (delay * 2).min(config.retry)
                                };
                            }
                        }
                    }
                    Err(TokenError::SignedOut) => {
                        delay = config.retry;
                    }
                    Err(err) => {
                        tracing::warn!(error = %err, "device-room: token unavailable; retrying");
                        delay = (delay * 2).min(config.retry);
                    }
                }
                // Drain stale events (our own dial success notifies too) so
                // only wakes/successes DURING this wait cut it short.
                while online.try_recv().is_ok() {}
                tokio::select! {
                    _ = tokio::time::sleep(delay + jitter()) => {}
                    // Wake = redial NOW (the old socket died with the suspend).
                    _ = wake.recv() => { delay = HOST_REJOIN_MIN; }
                    // A sibling dial succeeded = the network is back.
                    _ = online.recv() => { delay = HOST_REJOIN_MIN; }
                    _ = token_changed(&mut token_changes) => { delay = HOST_REJOIN_MIN; }
                }
            }
        });
        Self { task }
    }
}

impl Drop for HostRelay {
    fn drop(&mut self) {
        self.task.abort();
    }
}

/// Floor for host-relay rejoins after a clean/healthy session end — the DO
/// evicting an idle host must not leave a multi-second unreachable window.
const HOST_REJOIN_MIN: Duration = Duration::from_millis(250);
/// In-call dial retries (see [`LinkCache::client`]): total attempts, and the
/// spacing multiplier between them (1.5s, then 3s — ~4.5s of cover, several
/// times the host's post-eviction rejoin window).
const DIAL_ATTEMPTS: u32 = 3;
const DIAL_RETRY_SPACING: Duration = Duration::from_millis(1500);
/// A session that lasted at least this long counts as healthy: its end is the
/// DO's lifecycle, not our failure, so the rejoin does not escalate.
const HOST_HEALTHY_SESSION: Duration = Duration::from_secs(30);

fn jitter() -> Duration {
    // Cheap decorrelation without a rand dependency.
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.subsec_nanos())
        .unwrap_or(0);
    Duration::from_millis(u64::from(nanos) % 2_000)
}

/// One per-client virtual connection: `in_tx` feeds the ndjson dispatch loop
/// ([`serve_connection`]); its replies are pumped back as `{to: connId}` frames.
///
/// Teardown is by channel closure, NOT task abort: dropping `in_tx` ends the dispatch
/// loop, which aborts its in-flight request tasks (streams included); their reply senders
/// drop and the pump task drains out. Aborting the dispatch loop directly would strand
/// the request tasks it spawned.
struct VirtualConn {
    in_tx: mpsc::Sender<String>,
    /// Set when the reader dropped this connection for not keeping up: once
    /// its replies have drained, the pump tells the client (see
    /// [`spawn_conn_pump`]).
    unavailable: Arc<AtomicBool>,
}

fn make_virtual_conn(
    service: Arc<dyn RpcService>,
    conn_id: String,
    host_out: Arc<HostOutbox>,
) -> VirtualConn {
    let (in_tx, in_rx) = mpsc::channel::<String>(256);
    let (srv_out_tx, srv_out_rx) = mpsc::channel::<String>(256);
    tokio::spawn(serve_connection(service, srv_out_tx, in_rx));
    let unavailable = Arc::new(AtomicBool::new(false));
    spawn_conn_pump(conn_id, srv_out_rx, host_out, unavailable.clone());
    VirtualConn { in_tx, unavailable }
}

/// Pump one connection's replies into the host's outbox. When the
/// connection was dropped as unavailable, its `peer_unavailable` error goes
/// last: after every reply already produced (the dispatch loop ending drops
/// the reply channel only after its request tasks end) and, in the outbox,
/// after every frame still queued for that connection. The client closes its
/// link on that error, so a reply it overtook would be lost, and a caller
/// could retry a call the host had already completed.
fn spawn_conn_pump(
    conn_id: String,
    mut srv_out_rx: mpsc::Receiver<String>,
    host_out: Arc<HostOutbox>,
    unavailable: Arc<AtomicBool>,
) {
    tokio::spawn(async move {
        while let Some(text) = srv_out_rx.recv().await {
            let header = DeviceFrameHeader::new(RPC_KIND, RPC_KIND).with_to(conn_id.clone());
            match encode_device_frame(&header, text.as_bytes()) {
                Ok(frame) => {
                    // Each RPC id is its own logical stream: replies to
                    // different calls may pass each other, one call's
                    // frames never do (relay_outbox.rs).
                    let stream = StreamKey::of_rpc(conn_id.as_str(), text.as_bytes());
                    if host_out.data(stream, frame).await.is_err() {
                        break; // relay socket gone
                    }
                }
                Err(err) => tracing::error!(error = %err, "device-room: frame encode failed"),
            }
        }
        if unavailable.load(Ordering::Acquire) {
            let reply = DeviceFrameHeader::new(RPC_KIND, RELAY_KIND).with_to(conn_id.clone());
            if let Ok(frame) = encode_device_frame(&reply, br#"{"error":"peer_unavailable"}"#) {
                host_out.after_conn(&conn_id, frame);
            }
        }
    });
}

/// One relay session: connect as host, serve RPC per client conn, until the socket drops.
async fn host_session(
    url: &str,
    service: &Arc<dyn RpcService>,
    on_nudge: &NudgeHandler,
) -> Result<(), RpcError> {
    let ws = harness_sync::dial::connect_ws(url)
        .await
        .map_err(|e| RpcError::Transport(format!("device room unreachable: {e}")))?;
    tracing::info!("device-room: host connected");
    // Every client's replies share this socket: a lane queue, not a FIFO,
    // decides what goes next (relay_outbox.rs).
    let delivery = Arc::new(harness_sync::socket::Delivery::default());
    let out_tx = HostOutbox::new(Some(delivery.clone()));
    let (in_tx, mut in_rx) = mpsc::channel::<Vec<u8>>(1);
    let transport = harness_sync::socket::pump_outbox(
        ws,
        OutboxReader(out_tx.clone()),
        in_tx,
        WsMessage::Binary,
        binary_frame,
        host_keepalive(),
        silence_lease(),
        Some(delivery),
    );
    let mut conns: HashMap<String, VirtualConn> = HashMap::new();
    let dispatch = async {
        while let Some(bytes) = in_rx.recv().await {
            handle_host_frame(&bytes, &mut conns, service, &out_tx, on_nudge).await;
        }
    };
    // Poll the transport even when a virtual RPC connection is backpressured.
    // Ending either side drops the socket and all per-client dispatch inputs.
    tokio::select! {
        _ = transport => {},
        _ = dispatch => {},
    }
    Ok(())
}

fn binary_frame(frame: WsMessage) -> Option<Vec<u8>> {
    match frame {
        WsMessage::Binary(bytes) => Some(bytes),
        _ => None,
    }
}

async fn handle_host_frame(
    bytes: &[u8],
    conns: &mut HashMap<String, VirtualConn>,
    service: &Arc<dyn RpcService>,
    out_tx: &Arc<HostOutbox>,
    on_nudge: &NudgeHandler,
) {
    let (header, payload) = match decode_device_frame(bytes) {
        Ok(frame) => frame,
        Err(err) => {
            tracing::warn!(error = %err, "device-room: malformed frame — skipping");
            return;
        }
    };
    if header.k == RELAY_KIND {
        // Relay control: a client went away (`client_closed` carries `from`; a bounced
        // `client_gone` carries `to`) — tear down that conn's RPC server.
        let code = relay_error_code(&payload).unwrap_or_default();
        if let Some(conn_id) = header.from.as_deref().or(header.to.as_deref()) {
            tracing::debug!(conn = %conn_id, %code, "device-room: client conn torn down");
            conns.remove(conn_id);
        }
        return;
    }
    if header.k == ECHO_KIND {
        // App-level liveness: echo straight back to the sender — the
        // client's proof the edge↔host leg is alive (auto-pongs only prove
        // its client↔edge leg).
        if let Some(from) = header.from {
            let reply = DeviceFrameHeader::new(ECHO_KIND, ECHO_KIND).with_to(from);
            match encode_device_frame(&reply, &payload) {
                Ok(frame) => {
                    out_tx.control(frame);
                }
                Err(err) => tracing::error!(error = %err, "device-room: echo encode failed"),
            }
        }
        return;
    }
    if header.k == NUDGE_KIND && header.from.is_none() {
        #[derive(Deserialize, Serialize)]
        #[serde(rename_all = "camelCase")]
        struct Nudge {
            chat_id: String,
            #[serde(default)]
            token: Option<String>,
        }
        match serde_json::from_slice::<Nudge>(&payload) {
            Ok(nudge) => {
                // Acknowledge local durable admission, never mere receipt or
                // successful socket send. Old edges omit token and need no ACK.
                if on_nudge(nudge.chat_id.clone()) && nudge.token.is_some() {
                    if let Ok(frame) = encode_device_frame(
                        &DeviceFrameHeader::new(&nudge.chat_id, "nudgeAck"),
                        &payload,
                    ) {
                        out_tx.control(frame);
                    }
                }
            }
            Err(_) => tracing::warn!("device-room: malformed nudge — ignoring"),
        }
        return;
    }
    if header.k != RPC_KIND {
        return; // future stream kinds (term, tunnel)
    }
    let Some(from) = header.from else {
        return;
    };
    let conn = conns
        .entry(from.clone())
        .or_insert_with_key(|id| make_virtual_conn(service.clone(), id.clone(), out_tx.clone()));
    let text = String::from_utf8_lossy(&payload).into_owned();
    if conn.in_tx.try_send(text).is_err() {
        // This reader serves every peer. Never wait here for one client's dispatcher.
        // Closing its link also fails its pending RPCs instead of silently losing one.
        tracing::warn!("device-room: dropping unavailable virtual RPC connection");
        if let Some(conn) = conns.remove(&from) {
            // Dropping `in_tx` ends its dispatch loop; its pump sends the
            // error once the replies before it are out (spawn_conn_pump).
            conn.unavailable.store(true, Ordering::Release);
        }
    }
}

// ---------------------------------------------------------------------------
// Client link
// ---------------------------------------------------------------------------

/// The client end: one WebSocket to a peer device's relay carrying a single RPC stream,
/// exposed as an ordinary [`RpcClient`]. `host_offline` / `host_closed` relay frames (and
/// socket drops) mark the link down — in-flight calls fail with [`RpcError::Closed`] and
/// [`LinkCache`] evicts the entry so the next call re-dials.
pub struct DeviceLink {
    client: Arc<RpcClient>,
    closed_rx: watch::Receiver<Option<String>>,
    /// Liveness checks: the pump sends an echo for each and answers it when
    /// the next frame from the host arrives.
    liveness_tx: mpsc::Sender<oneshot::Sender<()>>,
    /// One check after a timed-out call at a time.
    checking: AtomicBool,
    pump: tokio::task::JoinHandle<()>,
}

impl DeviceLink {
    pub async fn connect(url: &str) -> Result<Self, RpcError> {
        Self::connect_for_peer(url, None).await
    }

    async fn connect_for_peer(
        url: &str,
        peer: Option<DirectControlPeer>,
    ) -> Result<Self, RpcError> {
        let ws = harness_sync::dial::connect_ws(url)
            .await
            .map_err(|e| RpcError::Transport(format!("device room unreachable: {e}")))?;
        Ok(Self::from_socket(ws, peer))
    }

    fn from_socket<S>(
        ws: harness_sync::socket::Connection<S>,
        peer: Option<DirectControlPeer>,
    ) -> Self
    where
        S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send + 'static,
    {
        let (wire_tx, wire_rx) = mpsc::channel::<Vec<u8>>(1);
        let (wire_in, mut wire_out) = mpsc::channel::<Vec<u8>>(1);
        let (out_tx, mut out_rx) = mpsc::channel::<String>(256);
        let (in_tx, in_rx) = mpsc::channel::<String>(256);
        let (closed_tx, closed_rx) = watch::channel::<Option<String>>(None);
        let (liveness_tx, mut liveness_rx) = mpsc::channel::<oneshot::Sender<()>>(8);

        // Once the host echoes, the echo is the keepalive: it crosses the
        // client↔edge leg too, and its answer feeds the silence lease. The
        // transport's own pings then add nothing (old hosts keep them).
        let pings_off = Arc::new(AtomicBool::new(false));
        let pump = tokio::spawn(async move {
            let transport = harness_sync::socket::pump_outbox(
                ws,
                wire_rx,
                wire_in,
                WsMessage::Binary,
                binary_frame,
                harness_sync::socket::Keepalive {
                    interval: client_ping_interval(),
                    max_gap: Some(CLIENT_PING_MAX_GAP),
                    off: Some(pings_off.clone()),
                },
                silence_lease(),
                None,
            );
            let protocol = async {
                // Checked ten times an interval: an echo goes once nothing
                // from the host has proven the path for an interval and
                // none went in the last interval. An idle link echoes about
                // every interval, as before; RPC traffic makes the echo
                // unnecessary. The deadline below is unchanged.
                let every = client_ping_interval();
                let mut ping = tokio::time::interval(every / KEEPALIVE_CHECKS);
                ping.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
                ping.tick().await; // consume the immediate first tick
                // End-to-end liveness (see ECHO_DEADLINE): armed only once the
                // host has echoed at least once, so old hosts keep working.
                let mut last_echo = tokio::time::Instant::now();
                let mut last_echo_sent = last_echo;
                let mut echo_seen = false;
                // Liveness checks waiting for the next frame from the host.
                let mut waiting: Vec<oneshot::Sender<()>> = Vec::new();
                let echo_frame =
                    encode_device_frame(&DeviceFrameHeader::new(ECHO_KIND, ECHO_KIND), &[])
                        .unwrap_or_default();
                // First echo right away: fast feature detection + instant proof
                // the host leg is alive (the dial's readiness probe proves it
                // too; this seeds the ongoing cadence).
                if !echo_frame.is_empty() {
                    let _ = wire_tx.send(echo_frame.clone()).await;
                }
                loop {
                    tokio::select! {
                        frame = out_rx.recv() => match frame {
                            Some(text) => {
                                let header = DeviceFrameHeader::new(RPC_KIND, RPC_KIND);
                                let encoded = match encode_device_frame(&header, text.as_bytes()) {
                                    Ok(bytes) => bytes,
                                    Err(err) => {
                                        tracing::error!(error = %err, "device-room: frame encode failed");
                                        continue;
                                    }
                                };
                                if wire_tx.send(encoded).await.is_err() {
                                    break "connection lost".to_string();
                                }
                            }
                            None => {
                                break "closed".to_string();
                            }
                        },
                        message = wire_out.recv() => match message {
                            Some(bytes) => {
                                match decode_device_frame(&bytes) {
                                    Ok((header, payload)) if header.k == RELAY_KIND => {
                                        // host_offline / host_closed: surface as link-down.
                                        let code = relay_error_code(&payload)
                                            .unwrap_or_else(|| "relay error".into());
                                        tracing::info!(%code, "device-room: link down");
                                        break code;
                                    }
                                    Ok((header, payload)) if header.k == RPC_KIND => {
                                        // An RPC frame from the host proves the
                                        // whole path just as well as an echo.
                                        last_echo = tokio::time::Instant::now();
                                        for check in waiting.drain(..) {
                                            let _ = check.send(());
                                        }
                                        let text = String::from_utf8_lossy(&payload).into_owned();
                                        if in_tx.send(text).await.is_err() {
                                            break "client dropped".to_string();
                                        }
                                    }
                                    Ok((header, _)) if header.k == ECHO_KIND => {
                                        last_echo = tokio::time::Instant::now();
                                        echo_seen = true;
                                        pings_off.store(true, Ordering::Relaxed);
                                        for check in waiting.drain(..) {
                                            let _ = check.send(());
                                        }
                                    }
                                    Ok(_) => {}
                                    Err(err) => {
                                        tracing::warn!(error = %err, "device-room: malformed frame");
                                    }
                                }
                            }
                            None => {
                                break "connection lost".to_string();
                            }
                        },
                        _ = ping.tick() => {
                            let now = tokio::time::Instant::now();
                            if now.duration_since(last_echo) < every
                                || now.duration_since(last_echo_sent) < every
                            {
                                continue;
                            }
                            last_echo_sent = now;
                            if !echo_frame.is_empty()
                                && wire_tx.send(echo_frame.clone()).await.is_err()
                            {
                                break "connection lost".to_string();
                            }
                        }
                        Some(check) = liveness_rx.recv() => {
                            waiting.push(check);
                            last_echo_sent = tokio::time::Instant::now();
                            if !echo_frame.is_empty()
                                && wire_tx.send(echo_frame.clone()).await.is_err()
                            {
                                break "connection lost".to_string();
                            }
                        }
                        _ = tokio::time::sleep_until(last_echo + client_echo_deadline()), if echo_seen => {
                            tracing::warn!("device-room: host echo silent past deadline; link suspect");
                            break "host echo silent".to_string();
                        }
                    }
                }
            };
            let reason = tokio::select! {
                _ = transport => "connection lost".to_string(),
                reason = protocol => reason,
            };
            // Dropping in_tx ends the RpcClient reader → pending calls fail Closed.
            let _ = closed_tx.send(Some(reason));
        });

        Self {
            client: Arc::new(RpcClient::new_relay(out_tx, in_rx, peer)),
            closed_rx,
            liveness_tx,
            checking: AtomicBool::new(false),
            pump,
        }
    }

    /// End-to-end liveness, now: send an echo and wait up to the echo
    /// deadline for any frame from the host (an echo or an RPC frame both
    /// prove the edge↔host leg). False if the link closes first. A host
    /// that never echoes answers only through RPC frames. The future holds
    /// no reference to the link, so it never keeps a dropped link alive.
    pub fn check_alive(&self) -> impl std::future::Future<Output = bool> + Send + 'static {
        let liveness = self.liveness_tx.clone();
        let closed = self.is_closed();
        async move {
            if closed {
                return false;
            }
            let (answered, answer) = oneshot::channel();
            let check = async { liveness.send(answered).await.is_ok() && answer.await.is_ok() };
            tokio::time::timeout(client_echo_deadline(), check)
                .await
                .unwrap_or(false)
        }
    }

    pub fn client(&self) -> Arc<RpcClient> {
        self.client.clone()
    }

    pub fn is_closed(&self) -> bool {
        self.closed_rx.borrow().is_some()
    }

    /// Watch that resolves to `Some(reason)` when the link drops.
    pub fn closed(&self) -> watch::Receiver<Option<String>> {
        self.closed_rx.clone()
    }
}

impl Drop for DeviceLink {
    fn drop(&mut self) {
        self.pump.abort();
    }
}

// ---------------------------------------------------------------------------
// Link cache
// ---------------------------------------------------------------------------

/// A dial-gate verdict on a peer device from the workspace layer (registry
/// presence). Only a definitive `Dark` parks dials; every ambiguous state
/// stays `Unknown` so a dead registry room (rows down, relay fine — the
/// 2026-08-18 03:45 incident shape) never blocks the relay.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PeerLiveness {
    Live,
    Dark,
    Unknown,
}

pub type PeerLivenessProbe = Arc<dyn Fn(&str) -> PeerLiveness + Send + Sync>;

pub struct LinkCacheConfig {
    pub edge_url: String,
    pub token: Arc<dyn TokenSource>,
    /// Locally provisioned direct-control signer. Without one the cache can
    /// still query peers, but never sends a protected action or offer.
    pub direct_control: Option<Arc<dyn DirectControlSigner>>,
    /// Exponential dial cooldown after failures (base, cap) — a dead peer must not be
    /// redialed at full cadence; callers fail fast in between (harness peers.ts behavior).
    pub cooldown_base: Duration,
    pub cooldown_max: Duration,
    /// Readiness probe budget: the relay accepts client joins even when the host is
    /// offline, so a `ListHarnesses` round-trip proves the path before caching.
    pub probe_timeout: Duration,
    /// Optional dial gate: a `Dark` verdict fails the call fast with NO dial.
    /// Without it, retrying callers hot-dialed devices that had been offline
    /// for days in 3-dial bursts every ~60s for the life of the app. Un-park
    /// is presence-driven: the workspace's peer-alive hook fires the moment
    /// heartbeats return, and the next call passes the gate.
    pub liveness: Option<PeerLivenessProbe>,
}

impl LinkCacheConfig {
    pub fn new(edge_url: impl Into<String>, token: Arc<dyn TokenSource>) -> Self {
        // Interactive remote control (remote folders, terminals, accounts) rides
        // this cache: one blip must cost seconds, not minutes. The old harness
        // 15s→5min curve punished a single failed dial with a 5-minute refusal;
        // here the first failure backs off 5s and even a dead peer is re-probed
        // within a minute. A generous probe budget keeps a slow-waking laptop
        // (radio up, engine still thawing) from counting as a failure.
        Self {
            edge_url: edge_url.into(),
            token,
            direct_control: None,
            cooldown_base: Duration::from_secs(5),
            cooldown_max: Duration::from_secs(60),
            probe_timeout: Duration::from_secs(10),
            liveness: None,
        }
    }
}

/// Consecutive failures older than this decay to zero — a blip an hour ago must
/// not escalate today's first retry up the backoff curve.
const FAILURE_DECAY: Duration = Duration::from_secs(600);

#[derive(Default)]
struct DialState {
    failures: u32,
    last_failure: Option<Instant>,
    cooldown_until: Option<Instant>,
}

/// Lazily-dialed, cached peer links keyed by device id — the Rust twin of harness's
/// `Peers`. Cache hits never wait behind an in-flight dial; dials to the same device are
/// serialized per device (a global lock would head-of-line-block healthy peers); links
/// self-evict when the transport drops; a failed RPC should call [`LinkCache::invalidate`]
/// so the next call re-dials.
pub struct LinkCache {
    config: LinkCacheConfig,
    revoked: AtomicBool,
    links: Mutex<HashMap<String, Arc<DeviceLink>>>,
    dial_state: Mutex<HashMap<String, DialState>>,
    dial_locks: Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>,
}

impl LinkCache {
    pub fn new(config: LinkCacheConfig) -> Arc<Self> {
        let cache = Arc::new(Self {
            config,
            revoked: AtomicBool::new(false),
            links: Mutex::new(HashMap::new()),
            dial_state: Mutex::new(HashMap::new()),
            dial_locks: Mutex::new(HashMap::new()),
        });
        // Wake = every cached link is half-open and every cooldown is moot
        // (the failures belonged to the pre-suspend network). Drop them so the
        // next call redials immediately with fresh credentials. An online
        // event (network path back / sibling dial success) likewise voids the
        // cooldowns — those failures belonged to the dead network — but keeps
        // live links, which a mere network *recovery* has not invalidated.
        // Skipped outside a runtime (sync unit tests).
        if tokio::runtime::Handle::try_current().is_ok() {
            let weak = Arc::downgrade(&cache);
            tokio::spawn(async move {
                let mut wake = harness_sync::wake::subscribe();
                let mut online = harness_sync::wake::subscribe_online();
                let mut token_changes = weak
                    .upgrade()
                    .and_then(|cache| cache.config.token.subscribe());
                loop {
                    tokio::select! {
                        result = wake.recv() => {
                            if result.is_err() { return; }
                            let Some(cache) = weak.upgrade() else { return };
                            lock(&cache.links).clear();
                            lock(&cache.dial_state).clear();
                            tracing::info!("peer: links + cooldowns cleared after wake");
                        }
                        result = online.recv() => {
                            if result.is_err() { return; }
                            let Some(cache) = weak.upgrade() else { return };
                            lock(&cache.dial_state).clear();
                        }
                        _ = token_changed(&mut token_changes) => {
                            let Some(cache) = weak.upgrade() else { return };
                            let signed_out = match cache.config.token.token().await {
                                Ok(_) => false,
                                Err(TokenError::SignedOut) => true,
                                Err(TokenError::TemporarilyUnavailable(_)) => continue,
                            };
                            if signed_out {
                                // Cached clients were authenticated when their sockets
                                // opened. Revocation must close them even though the
                                // server has not independently reaped those sockets yet.
                                cache.revoked.store(true, Ordering::Release);
                                lock(&cache.links).clear();
                            } else {
                                cache.revoked.store(false, Ordering::Release);
                            }
                            lock(&cache.dial_state).clear();
                            if signed_out {
                                tracing::info!("peer: credentials removed; links closed");
                            } else {
                                tracing::info!("peer: dial cooldowns cleared after token refresh");
                            }
                        }
                    }
                }
            });
        }
        cache
    }

    /// A live `RpcClient` to `device_id`'s engine (dialed + cached on first use).
    /// Transient dial failures retry in place a couple of times before
    /// surfacing: the host relay's DO periodically ends its session and
    /// rejoins within ~a second, and a user-facing call landing in that
    /// window should ride over it, not error (user report: refs/folders
    /// "unstable" vs the old app).
    pub async fn client(self: &Arc<Self>, device_id: &str) -> Result<Arc<RpcClient>, RpcError> {
        self.link(device_id).await.map(|link| link.client())
    }

    /// As the pairing candidate: present this device's signed offer to `target`.
    /// The host must have started an invitation, and only the host user can
    /// confirm it. Return this device's independently computed, checked code.
    pub async fn offer_control_pairing(self: &Arc<Self>, target: &str) -> Result<String, RpcError> {
        if target.trim().is_empty() {
            return Err(RpcError::BadParams("pairing target is required".into()));
        }
        if self.config.direct_control.is_none() {
            return Err(RpcError::Failed(
                "Verified direct controls require a signed-in device.".into(),
            ));
        }
        tokio::time::timeout(Duration::from_secs(20), async {
            // Hold the single socket through both steps; do not re-dial in
            // between or resubmit an offer if its reply is lost.
            let link = self.link(target).await?;
            link.client().offer_control_pairing().await
        })
        .await
        .map_err(|_| RpcError::Transport(format!("pairing offer to device {target} timed out")))?
    }

    /// One unary call to `device_id`, bounded by `deadline` as a whole: the
    /// dial and its readiness probe count against it, so a call never waits
    /// longer than its stated timeout. A call that runs out of time while
    /// dialing says the device could not be reached (nothing was sent); the
    /// dial itself carries on and records its outcome for later calls.
    ///
    /// A call that runs out of time does not condemn the link. Other calls
    /// and streams to the device share it, and a slow or lost reply on a
    /// healthy link is that call's problem alone. The timeout starts an
    /// echo check instead ([`DeviceLink::check_alive`]); only a link that
    /// fails it is dropped, so the next call re-dials. A transport error on
    /// the call (closed link, broken socket) drops the link at once.
    pub async fn call(
        self: &Arc<Self>,
        device_id: &str,
        method: &str,
        params: serde_json::Value,
        deadline: Duration,
    ) -> Result<serde_json::Value, RpcError> {
        let until = tokio::time::Instant::now() + deadline;
        let timed_out = || {
            RpcError::Transport(format!(
                "no reply from device {device_id} for {method} within {}s",
                deadline.as_secs()
            ))
        };
        let link = match self.cached(device_id) {
            Some(link) if !self.revoked.load(Ordering::Acquire) => link,
            _ => {
                // The dial sequence runs in its own task and finishes even
                // if this caller gives up: a link it brings up is cached
                // for the next call, and a failed sequence still feeds the
                // backoff, so later calls fail fast instead of each
                // spending its whole deadline dialing again.
                let dial = tokio::spawn({
                    let cache = self.clone();
                    let device_id = device_id.to_string();
                    async move { cache.link(&device_id).await }
                });
                match tokio::time::timeout_at(until, dial).await {
                    Ok(Ok(dialed)) => dialed?,
                    Ok(Err(failed)) => {
                        return Err(RpcError::Transport(format!(
                            "peer {device_id}: dial failed: {failed}"
                        )));
                    }
                    Err(_) => {
                        return Err(RpcError::Transport(format!(
                            "could not reach device {device_id} within {deadline:?} \
                             ({method} was not sent)"
                        )));
                    }
                }
            }
        };
        let client = link.client();
        match tokio::time::timeout_at(until, client.call(method, params)).await {
            Ok(Ok(value)) => Ok(value),
            Ok(Err(err)) => {
                if matches!(err, RpcError::Closed | RpcError::Transport(_)) {
                    self.evict(device_id, &link);
                }
                Err(err)
            }
            Err(_) => {
                // The remote may still finish the work; the caller gets a
                // retryable failure instead of hanging (the "Sending…"
                // wedge, 2026-08-18).
                self.check_after_timeout(device_id, &link);
                Err(timed_out())
            }
        }
    }

    /// After a timed-out call: keep the link if the host still echoes, drop
    /// it if not (a zombie path the relay's auto-pong hides, ws3 incident).
    fn check_after_timeout(self: &Arc<Self>, device_id: &str, link: &Arc<DeviceLink>) {
        if link.checking.swap(true, Ordering::AcqRel) {
            return;
        }
        let alive = link.check_alive();
        let cache = Arc::downgrade(self);
        let weak = Arc::downgrade(link);
        let device_id = device_id.to_string();
        tokio::spawn(async move {
            let alive = alive.await;
            let Some(link) = weak.upgrade() else { return };
            link.checking.store(false, Ordering::Release);
            if alive {
                tracing::debug!(device = %device_id, "peer: link answered after a timed-out call; keeping it");
                return;
            }
            tracing::warn!(device = %device_id, "peer: no echo after a timed-out call; dropping the link");
            if let Some(cache) = cache.upgrade() {
                cache.evict(&device_id, &link);
            }
        });
    }

    /// Drop `link` from the cache if it is still the cached one.
    fn evict(&self, device_id: &str, link: &Arc<DeviceLink>) {
        let mut links = lock(&self.links);
        if links
            .get(device_id)
            .is_some_and(|cached| Arc::ptr_eq(cached, link))
        {
            links.remove(device_id);
        }
    }

    async fn link(self: &Arc<Self>, device_id: &str) -> Result<Arc<DeviceLink>, RpcError> {
        if self.revoked.load(Ordering::Acquire) {
            return Err(RpcError::Transport("not signed in".into()));
        }
        // Fast path outside any lock.
        if let Some(link) = self.cached(device_id) {
            return Ok(link);
        }
        // Registry-dark gate: a device with no recent presence is not worth a
        // dial (let alone the 3-attempt sequence) — fail fast with zero
        // network traffic. A live cached link above always wins over the
        // verdict; ambiguity (registry down, unknown device) never parks.
        if let Some(probe) = &self.config.liveness
            && probe(device_id) == PeerLiveness::Dark
        {
            return Err(RpcError::Transport(format!(
                "peer {device_id}: device is offline (no recent presence)"
            )));
        }
        let dial_lock = {
            let mut locks = lock(&self.dial_locks);
            // The map only ever grew (one entry per peer ever dialed); prune
            // idle locks once it's clearly beyond any real org's device count.
            if locks.len() > 64 {
                locks.retain(|_, l| Arc::strong_count(l) > 1);
            }
            locks.entry(device_id.to_string()).or_default().clone()
        };
        let _guard = dial_lock.lock().await;
        // Re-check under the per-device lock: a concurrent dial may have won.
        if let Some(link) = self.cached(device_id) {
            return Ok(link);
        }
        if let Some(message) = self.cooling(device_id) {
            return Err(RpcError::Transport(message));
        }
        let mut last_err = None;
        for attempt in 0..DIAL_ATTEMPTS {
            if attempt > 0 {
                tokio::time::sleep(DIAL_RETRY_SPACING * attempt).await;
            }
            match self.dial(device_id).await {
                Ok(link) => {
                    lock(&self.dial_state).remove(device_id);
                    let mut links = lock(&self.links);
                    if self.revoked.load(Ordering::Acquire) {
                        return Err(RpcError::Transport("not signed in".into()));
                    }
                    links.insert(device_id.to_string(), link.clone());
                    drop(links);
                    self.spawn_evictor(device_id.to_string(), &link);
                    tracing::info!(device = %device_id, "peer: connected via device room");
                    return Ok(link);
                }
                Err(err) => {
                    tracing::debug!(device = %device_id, attempt, error = %err, "peer: dial attempt failed");
                    last_err = Some(err);
                }
            }
        }
        // Only the exhausted sequence counts as ONE failure on the cooldown
        // curve — the in-call retries must not escalate it by themselves.
        self.note_failure(device_id);
        Err(last_err.unwrap_or(RpcError::Closed))
    }

    /// Drop a cached link after a failed RPC so the next call re-dials.
    pub fn invalidate(&self, device_id: &str) {
        lock(&self.links).remove(device_id);
    }

    /// Close every authenticated peer socket. Future dials still consult the
    /// live token provider and therefore remain disabled while signed out.
    pub fn disconnect_all(&self) {
        self.revoked.store(true, Ordering::Release);
        lock(&self.links).clear();
        lock(&self.dial_state).clear();
    }

    /// Data-driven cooldown reset: called when out-of-band evidence says the
    /// peer is alive again (fresh workspace presence heartbeat). The next call
    /// dials immediately instead of waiting out the backoff window.
    pub fn reset_cooldown(&self, device_id: &str) {
        if lock(&self.dial_state).remove(device_id).is_some() {
            tracing::info!(device = %device_id, "peer: cooldown cleared (peer is alive)");
        }
    }

    fn cached(&self, device_id: &str) -> Option<Arc<DeviceLink>> {
        let mut links = lock(&self.links);
        match links.get(device_id) {
            Some(link) if !link.is_closed() => Some(link.clone()),
            Some(_) => {
                links.remove(device_id);
                None
            }
            None => None,
        }
    }

    fn cooling(&self, device_id: &str) -> Option<String> {
        let state = lock(&self.dial_state);
        let entry = state.get(device_id)?;
        let until = entry.cooldown_until?;
        let now = Instant::now();
        if now >= until {
            return None;
        }
        Some(format!(
            "peer {device_id}: unreachable (backing off after {} failed dials; retrying in ~{}s)",
            entry.failures,
            (until - now).as_secs().max(1)
        ))
    }

    fn note_failure(&self, device_id: &str) {
        let mut state = lock(&self.dial_state);
        let entry = state.entry(device_id.to_string()).or_default();
        // Stale streaks restart the curve rather than escalating it.
        if entry
            .last_failure
            .is_some_and(|at| at.elapsed() > FAILURE_DECAY)
        {
            entry.failures = 0;
        }
        entry.last_failure = Some(Instant::now());
        entry.failures += 1;
        let backoff = self
            .config
            .cooldown_base
            .saturating_mul(1u32 << (entry.failures - 1).min(16))
            .min(self.config.cooldown_max);
        entry.cooldown_until = Some(Instant::now() + backoff);
    }

    async fn dial(&self, device_id: &str) -> Result<Arc<DeviceLink>, RpcError> {
        // Fresh token on every attempt — an expired one is never reused.
        let token = self
            .config
            .token
            .token()
            .await
            .map_err(|e| RpcError::Transport(e.to_string()))?;
        let conn_id = uuid::Uuid::new_v4().to_string();
        let url = device_room_ws_url(
            &self.config.edge_url,
            device_id,
            "client",
            Some(&conn_id),
            &token,
        );
        tracing::info!(device = %device_id, "peer: dialing via device room");
        // Bounded connect: a wedged edge socket must not hold forwarding open.
        const DIAL_CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
        let peer = self
            .config
            .direct_control
            .clone()
            .map(|signer| DirectControlPeer {
                host_id: device_id.to_string(),
                signer,
            });
        let link = tokio::time::timeout(
            DIAL_CONNECT_TIMEOUT,
            DeviceLink::connect_for_peer(&url, peer),
        )
        .await
        .map_err(|_| RpcError::Transport(format!("peer {device_id}: connect timed out")))?;
        let link = Arc::new(link?);
        // Readiness probe: prove the host answers before caching (an offline host bounces
        // host_offline, which closes the link and fails this call fast).
        let client = link.client();
        let probe = client.call(crate::methods::LIST_HARNESSES, serde_json::json!({}));
        tokio::time::timeout(self.config.probe_timeout, probe)
            .await
            .map_err(|_| {
                RpcError::Transport(format!("peer {device_id}: readiness check timed out"))
            })?
            .map_err(|e| {
                RpcError::Transport(format!("peer {device_id}: readiness check failed: {e}"))
            })?;
        Ok(link)
    }

    fn spawn_evictor(self: &Arc<Self>, device_id: String, link: &Arc<DeviceLink>) {
        let mut closed = link.closed();
        let cache = Arc::downgrade(self);
        let link_ptr = Arc::as_ptr(link) as usize;
        tokio::spawn(async move {
            loop {
                if closed.borrow().is_some() {
                    break;
                }
                if closed.changed().await.is_err() {
                    break;
                }
            }
            let Some(cache) = cache.upgrade() else { return };
            let mut links = lock(&cache.links);
            // Evict only if this exact link is still the cached one.
            if links
                .get(&device_id)
                .is_some_and(|l| Arc::as_ptr(l) as usize == link_ptr)
            {
                tracing::info!(device = %device_id, "peer: link dropped — evicting");
                links.remove(&device_id);
            }
        });
    }
}

// ---------------------------------------------------------------------------
// Codec tests — vectors ported from edge/src/device-frame.test.ts
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    #[tokio::test(start_paused = true)]
    async fn blocked_relay_upload_closes_link_and_fails_pending_rpc() {
        use tokio_tungstenite::{WebSocketStream, tungstenite::protocol::Role};
        let (client, _peer) = tokio::io::duplex(64);
        let (client, progress) = harness_sync::socket::ProgressIo::new(client);
        let socket = harness_sync::socket::Connection {
            socket: WebSocketStream::from_raw_socket(client, Role::Client, None).await,
            progress,
        };
        let link = DeviceLink::from_socket(socket, None);
        let client = link.client();
        let request = client.call(
            "test.upload",
            serde_json::json!({"bytes": "x".repeat(4096)}),
        );
        let result = tokio::time::timeout(SILENCE_LEASE + Duration::from_secs(1), request)
            .await
            .expect("blocked upload stranded the RPC");
        assert!(matches!(result, Err(RpcError::Closed)));
        assert!(link.is_closed());
    }

    #[tokio::test(start_paused = true)]
    async fn dropping_link_releases_a_blocked_transport() {
        use tokio::io::AsyncReadExt;
        use tokio_tungstenite::{WebSocketStream, tungstenite::protocol::Role};
        let (client, mut peer) = tokio::io::duplex(8);
        let (client, progress) = harness_sync::socket::ProgressIo::new(client);
        let socket = harness_sync::socket::Connection {
            socket: WebSocketStream::from_raw_socket(client, Role::Client, None).await,
            progress,
        };
        let link = DeviceLink::from_socket(socket, None);
        tokio::task::yield_now().await; // initial echo fills the uplink
        drop(link);
        let mut received = Vec::new();
        tokio::time::timeout(Duration::from_secs(1), peer.read_to_end(&mut received))
            .await
            .expect("dropping the link leaked the socket")
            .unwrap();
        assert!(!received.is_empty());
    }

    use super::*;

    /// The relay times a host only by its text pings (75 s window), and no
    /// text ping can go out while one fragmented message is on the wire. A
    /// host that keeps receiving traffic pings only at its maximum gap; a
    /// long reply starting late in that gap used to leave the relay without
    /// a ping for longer than its window, and the host read as offline to
    /// every other client. Over a 64 KiB/s uplink, a 55 s reply starting
    /// 25 s after the last observed ping must not open a gap near 75 s.
    #[tokio::test(start_paused = true)]
    async fn a_long_send_keeps_host_pings_inside_the_relay_window() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio_tungstenite::{WebSocketStream, tungstenite::protocol::Role};
        const RELAY_WINDOW: Duration = Duration::from_secs(75);
        const UPLINK: usize = 64 * 1024;
        let (host_end, shaper_host) = tokio::io::duplex(64 * 1024);
        let (shaper_relay, relay_end) = tokio::io::duplex(64 * 1024);
        let (mut from_host, mut to_host) = tokio::io::split(shaper_host);
        let (mut from_relay, mut to_relay) = tokio::io::split(shaper_relay);
        // The host's uplink: UPLINK bytes a second. The downlink is free.
        tokio::spawn(async move {
            let mut buf = vec![0u8; 4096];
            while let Ok(n) = from_host.read(&mut buf).await {
                if n == 0 {
                    break;
                }
                tokio::time::sleep(Duration::from_secs_f64(n as f64 / UPLINK as f64)).await;
                if to_relay.write_all(&buf[..n]).await.is_err() {
                    break;
                }
            }
        });
        tokio::spawn(async move {
            let _ = tokio::io::copy(&mut from_relay, &mut to_host).await;
        });
        let (host_io, progress) = harness_sync::socket::ProgressIo::new(host_end);
        let host = harness_sync::socket::Connection {
            socket: WebSocketStream::from_raw_socket(host_io, Role::Client, None).await,
            progress,
        };
        let (out_tx, out_rx) = mpsc::channel::<Vec<u8>>(1);
        let (in_tx, mut in_rx) = mpsc::channel::<Vec<u8>>(8);
        tokio::spawn(async move { while in_rx.recv().await.is_some() {} });
        let delivery = Arc::new(harness_sync::socket::Delivery::default());
        let pump = tokio::spawn(harness_sync::socket::pump_outbox(
            host,
            out_rx,
            in_tx,
            WsMessage::Binary,
            binary_frame,
            host_keepalive(),
            silence_lease(),
            Some(delivery),
        ));
        // The relay: answers text pings, notes when they arrive, and keeps
        // client traffic flowing to the host every 2 s.
        let relay = WebSocketStream::from_raw_socket(relay_end, Role::Server, None).await;
        let (mut relay_tx, mut relay_rx) = futures::StreamExt::split(relay);
        let pings = Arc::new(Mutex::new(Vec::<tokio::time::Instant>::new()));
        let delivered = Arc::new(AtomicBool::new(false));
        tokio::spawn({
            let pings = pings.clone();
            let delivered = delivered.clone();
            async move {
                use futures::{SinkExt, StreamExt};
                let mut traffic = tokio::time::interval(Duration::from_secs(2));
                loop {
                    tokio::select! {
                        frame = relay_rx.next() => match frame {
                            Some(Ok(WsMessage::Text(text))) if text == "ping" => {
                                lock(&pings).push(tokio::time::Instant::now());
                                let _ = relay_tx.send(WsMessage::Text("pong".into())).await;
                            }
                            Some(Ok(WsMessage::Binary(bytes))) if bytes.len() > 1024 => {
                                delivered.store(true, Ordering::Relaxed);
                            }
                            Some(Ok(_)) => {}
                            _ => return,
                        },
                        _ = traffic.tick() => {
                            let _ = relay_tx.send(WsMessage::Binary(b"x".to_vec())).await;
                        }
                    }
                }
            }
        });
        let started = tokio::time::Instant::now();
        while lock(&pings).is_empty() {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        tokio::time::sleep(Duration::from_secs(25)).await;
        out_tx.send(vec![7u8; 55 * UPLINK]).await.unwrap();
        while !delivered.load(Ordering::Relaxed) {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        tokio::time::sleep(Duration::from_secs(20)).await;
        assert!(!pump.is_finished(), "the host socket stayed up");
        let pings = lock(&pings).clone();
        let mut gaps: Vec<Duration> = std::iter::once(pings[0] - started)
            .chain(pings.windows(2).map(|pair| pair[1] - pair[0]))
            .collect();
        gaps.sort();
        let worst = *gaps.last().unwrap();
        assert!(
            worst + Duration::from_secs(5) < RELAY_WINDOW,
            "the relay went {worst:?} without a host ping (window {RELAY_WINDOW:?})"
        );
        pump.abort();
    }

    /// A connection dropped for not keeping up gets `peer_unavailable`, and
    /// its client closes the link on it. Replies the host already produced
    /// for that connection must reach the client first: overtaken, they are
    /// lost, and a caller may retry a call that already ran.
    #[tokio::test(start_paused = true)]
    async fn peer_unavailable_follows_the_replies_already_queued_for_its_connection() {
        use harness_sync::socket::Outbox;
        struct Idle;
        #[async_trait]
        impl RpcService for Idle {
            async fn handle(
                &self,
                _: &str,
                _: serde_json::Value,
            ) -> Result<crate::RpcReply, RpcError> {
                std::future::pending().await
            }
        }
        let service: Arc<dyn RpcService> = Arc::new(Idle);
        let on_nudge: NudgeHandler = Arc::new(|_| false);
        let out = HostOutbox::new(None);
        let mut frames = OutboxReader(out.clone());
        let (replies, srv_rx) = mpsc::channel::<String>(8);
        let unavailable = Arc::new(AtomicBool::new(false));
        spawn_conn_pump("slow".into(), srv_rx, out.clone(), unavailable.clone());
        // Two calls the host already finished: their replies are queued.
        replies
            .send(r#"{"id":1,"ok":"done"}"#.into())
            .await
            .unwrap();
        replies
            .send(r#"{"id":2,"ok":"done"}"#.into())
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_millis(10)).await;
        // A third request finds its dispatch queue full.
        let (full, _held) = mpsc::channel(1);
        full.try_send(String::new()).unwrap();
        let mut conns = HashMap::from([(
            "slow".into(),
            VirtualConn {
                in_tx: full,
                unavailable,
            },
        )]);
        let mut header = DeviceFrameHeader::new(RPC_KIND, RPC_KIND);
        header.from = Some("slow".into());
        let request = encode_device_frame(&header, br#"{"id":3,"method":"Echo"}"#).unwrap();
        handle_host_frame(&request, &mut conns, &service, &out, &on_nudge).await;
        assert!(!conns.contains_key("slow"));
        drop(replies); // its dispatch loop ended
        let mut seen = Vec::new();
        for _ in 0..3 {
            let frame = tokio::time::timeout(Duration::from_secs(1), frames.next())
                .await
                .expect("frame")
                .unwrap();
            let (h, p) = decode_device_frame(&frame).unwrap();
            assert_eq!(h.to.as_deref(), Some("slow"));
            seen.push(if h.k == RELAY_KIND {
                relay_error_code(&p).unwrap()
            } else {
                serde_json::from_slice::<serde_json::Value>(&p).unwrap()["id"].to_string()
            });
        }
        assert_eq!(seen, ["1", "2", "peer_unavailable"]);
    }

    #[tokio::test(start_paused = true)]
    async fn a_full_virtual_queue_does_not_delay_a_healthy_peer_or_liveness() {
        use harness_sync::socket::Outbox;
        struct Echo;
        #[async_trait]
        impl RpcService for Echo {
            async fn handle(
                &self,
                _: &str,
                params: serde_json::Value,
            ) -> Result<crate::RpcReply, RpcError> {
                Ok(crate::RpcReply::Value(params))
            }
        }
        fn incoming(from: &str, kind: &str, payload: &[u8]) -> Vec<u8> {
            let mut h = DeviceFrameHeader::new(kind, kind);
            h.from = Some(from.into());
            encode_device_frame(&h, payload).unwrap()
        }
        let service: Arc<dyn RpcService> = Arc::new(Echo);
        let on_nudge: NudgeHandler = Arc::new(|id| id == "chat");
        let out = HostOutbox::new(None);
        let mut replies = OutboxReader(out.clone());
        let (full, _held) = mpsc::channel(1);
        full.try_send(String::new()).unwrap();
        let (slow_replies, slow_srv_rx) = mpsc::channel::<String>(1);
        let slow_unavailable = Arc::new(AtomicBool::new(false));
        spawn_conn_pump(
            "slow".into(),
            slow_srv_rx,
            out.clone(),
            slow_unavailable.clone(),
        );
        let mut conns = HashMap::from([(
            "slow".into(),
            VirtualConn {
                in_tx: full,
                unavailable: slow_unavailable,
            },
        )]);
        let request = br#"{"id":1,"method":"Echo","params":"ready"}"#;
        tokio::time::timeout(Duration::from_secs(1), async {
            // Start the healthy dispatcher first; evicting the other peer must preserve it.
            handle_host_frame(
                &incoming("ok", RPC_KIND, request),
                &mut conns,
                &service,
                &out,
                &on_nudge,
            )
            .await;
            handle_host_frame(
                &incoming("slow", RPC_KIND, request),
                &mut conns,
                &service,
                &out,
                &on_nudge,
            )
            .await;
            assert!(!conns.contains_key("slow") && conns.contains_key("ok"));
            drop(slow_replies); // its dispatch loop ended
            handle_host_frame(
                &incoming("ok", ECHO_KIND, b"alive"),
                &mut conns,
                &service,
                &out,
                &on_nudge,
            )
            .await;
            let nudge = encode_device_frame(
                &DeviceFrameHeader::new("chat", NUDGE_KIND),
                br#"{"chatId":"chat","token":"tick"}"#,
            )
            .unwrap();
            handle_host_frame(&nudge, &mut conns, &service, &out, &on_nudge).await;
            let mut kinds = Vec::new();
            for _ in 0..4 {
                let (h, p) = decode_device_frame(&replies.next().await.unwrap()).unwrap();
                match h.k.as_str() {
                    RELAY_KIND => {
                        assert_eq!(h.to.as_deref(), Some("slow"));
                        assert_eq!(relay_error_code(&p).as_deref(), Some("peer_unavailable"));
                    }
                    RPC_KIND => {
                        assert_eq!(h.to.as_deref(), Some("ok"));
                        let v: serde_json::Value = serde_json::from_slice(&p).unwrap();
                        assert_eq!(v["ok"], "ready");
                    }
                    ECHO_KIND => {
                        assert_eq!(h.to.as_deref(), Some("ok"));
                        assert_eq!(p, b"alive");
                    }
                    "nudgeAck" => assert_eq!(h.s, "chat"),
                    other => panic!("unexpected reply: {other}"),
                }
                kinds.push(h.k);
            }
            kinds.sort();
            let mut expected = [RELAY_KIND, RPC_KIND, ECHO_KIND, "nudgeAck"];
            expected.sort();
            assert_eq!(kinds, expected);
        })
        .await
        .expect("peer dispatch stalled the shared reader");
    }

    fn header(s: &str, k: &str) -> DeviceFrameHeader {
        DeviceFrameHeader::new(s, k)
    }

    #[test]
    fn round_trips_header_and_payload() {
        // device-frame.test.ts: "round-trips header + payload"
        let payload = [1u8, 2, 3, 250, 255];
        let h = header("term-42", "term").with_to("conn-9");
        let frame = encode_device_frame(&h, &payload).expect("encode");
        let (decoded, out) = decode_device_frame(&frame).expect("decode");
        assert_eq!(decoded, h);
        assert_eq!(out, payload);
    }

    #[test]
    fn handles_empty_payloads_and_long_headers() {
        // device-frame.test.ts: "handles empty payloads and long headers" — the 200-char
        // stream id forces a multi-byte uleb128 length prefix.
        let mut h = header(&"x".repeat(200), "rpc");
        h.from = Some("conn-1".into());
        let frame = encode_device_frame(&h, &[]).expect("encode");
        let json_len = serde_json::to_vec(&h).expect("json").len();
        assert!(json_len > 0x7f, "vector must exercise multi-byte uleb128");
        assert_eq!(frame[0], (json_len & 0x7f) as u8 | 0x80);
        assert_eq!(frame[1], (json_len >> 7) as u8);
        let (decoded, out) = decode_device_frame(&frame).expect("decode");
        assert_eq!(decoded, h);
        assert!(out.is_empty());
    }

    #[test]
    fn byte_parity_with_ts_encoder() {
        // Byte-exact fixture computed from the TS encoder (uleb128 ‖ JSON.stringify
        // key order s,k,to,from ‖ payload).
        let frame = encode_device_frame(&header("a", "rpc"), &[1, 2]).expect("encode");
        let expected_json = br#"{"s":"a","k":"rpc"}"#;
        assert_eq!(frame[0] as usize, expected_json.len());
        assert_eq!(&frame[1..1 + expected_json.len()], expected_json);
        assert_eq!(&frame[1 + expected_json.len()..], &[1, 2]);

        let routed =
            encode_device_frame(&header("s1", "term").with_to("c9"), b"x").expect("encode");
        let expected = br#"{"s":"s1","k":"term","to":"c9"}"#;
        assert_eq!(routed[0] as usize, expected.len());
        assert_eq!(&routed[1..1 + expected.len()], expected);
    }

    #[test]
    fn decodes_relay_control_payloads() {
        let payload = br#"{"error":"host_offline"}"#;
        assert_eq!(relay_error_code(payload).as_deref(), Some(HOST_OFFLINE));
        assert_eq!(relay_error_code(b"not json"), None);
    }

    #[test]
    fn rejects_malformed_frames() {
        assert!(decode_device_frame(&[]).is_err()); // empty: truncated uleb128
        assert!(decode_device_frame(&[0x85]).is_err()); // continuation bit, no next byte
        assert!(decode_device_frame(&[10, b'{']).is_err()); // truncated header
        let mut minimal = vec![15u8];
        minimal.extend_from_slice(br#"{"s":"a","k":"b"}"#[..15].as_ref()); // wrong len: truncated JSON
        assert!(decode_device_frame(&minimal).is_err());
        let mut valid = vec![17u8];
        valid.extend_from_slice(br#"{"s":"a","k":"b"}"#);
        valid.push(9); // trailing payload byte
        let (h, p) = decode_device_frame(&valid).expect("valid minimal frame");
        assert_eq!((h.s.as_str(), h.k.as_str()), ("a", "b"));
        assert_eq!(p, vec![9]);
        assert!(decode_device_frame(&[0xff, 0xff, 0xff, 0xff, 0xff, 0x01]).is_err()); // overflow
    }

    #[test]
    fn ws_url_shapes() {
        let url = device_room_ws_url(
            "https://edge.example/",
            "dev-1",
            "client",
            Some("c1"),
            "tok",
        );
        assert_eq!(
            url,
            "wss://edge.example/device/dev-1/ws?role=client&connId=c1&token=tok"
        );
        let host = device_room_ws_url("http://localhost:26640", "d", "host", None, "t");
        assert_eq!(host, "ws://localhost:26640/device/d/ws?role=host&token=t");
    }
}
