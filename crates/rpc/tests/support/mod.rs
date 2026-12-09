//! Shared test support: an in-memory fake device room with a byte shaper.
//!
//! The fake implements the `DeviceRoom` DO's relay semantics (edge/src/device-room.ts):
//! route client frames to the single host socket with `from` stamped; route host frames
//! by `to` (bounce `client_gone` when the target left); host supersede (a new host join
//! closes the predecessor); `client_closed` on client disconnect; `host_closed` broadcast
//! on host disconnect; `host_offline` bounce when a client sends with no host; nudge
//! frames delivered to the host; the hibernation-safe `"ping"` → `"pong"` auto-response.
//!
//! Every accepted socket passes through a shaper before the WebSocket layer, so the
//! counts below are WebSocket bytes on the loopback wire (handshake included; no TLS).
//! Each link is keyed `"host"` or by its client `connId`, and per direction (`Up` =
//! peer → relay, `Down` = relay → peer) it can add a fixed delay, cap the byte rate,
//! stall for a time, or drop the connection at byte N. [`NonReadingClient`] is a client
//! that joins and never reads its socket.
//!
//! Loopback only: nothing leaves 127.0.0.1 and no account is involved.

// Each test binary uses a different subset.
#![allow(dead_code)]
// tungstenite's `accept_hdr_async` callback signature fixes the Err type as a full
// `Response` — its size is not ours to shrink.
#![allow(clippy::result_large_err)]

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures::{SinkExt, StreamExt};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{mpsc, watch};
use tokio::time::Instant;
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tokio_tungstenite::tungstenite::handshake::server::{
    Request as WsRequest, Response as WsResponse,
};

use harness_rpc::device_room::{
    CLIENT_CLOSED, CLIENT_GONE, HOST_CLOSED, HOST_OFFLINE, NUDGE_KIND, RELAY_KIND,
};
use harness_rpc::{
    DeviceFrameHeader, decode_device_frame, device_room_ws_url, encode_device_frame,
};

/// Key of the host link in [`FakeRelay::shape`], [`FakeRelay::meter`] and friends.
pub const HOST: &str = "host";
/// The client link's app-level liveness frame kind (`device_room::ECHO_KIND`).
pub const ECHO_KIND: &str = "echo";

// ---------------------------------------------------------------------------
// Shaper
// ---------------------------------------------------------------------------

/// One direction of a link.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Dir {
    /// Peer → relay.
    Up,
    /// Relay → peer.
    Down,
}

/// Impairment for one direction. The default passes bytes straight through.
#[derive(Debug, Clone, Copy, Default)]
pub struct Shape {
    /// Added one-way delay for every byte.
    pub delay: Duration,
    /// Serialization rate; `None` = unlimited.
    pub bytes_per_sec: Option<u64>,
    /// Close the whole connection once this many bytes went this way.
    pub drop_after: Option<u64>,
}

#[derive(Debug, Clone, Copy, Default)]
pub struct LinkShape {
    pub up: Shape,
    pub down: Shape,
}

impl LinkShape {
    /// The same delay and rate both ways.
    pub fn symmetric(delay: Duration, bytes_per_sec: Option<u64>) -> Self {
        let shape = Shape {
            delay,
            bytes_per_sec,
            drop_after: None,
        };
        Self {
            up: shape,
            down: shape,
        }
    }

    fn get(&self, dir: Dir) -> Shape {
        match dir {
            Dir::Up => self.up,
            Dir::Down => self.down,
        }
    }
}

/// Byte and WebSocket-message counters for one link (all its connections).
#[derive(Default)]
pub struct LinkMeter {
    up_bytes: AtomicU64,
    down_bytes: AtomicU64,
    up_frames: AtomicU64,
    down_frames: AtomicU64,
}

impl LinkMeter {
    fn add_bytes(&self, dir: Dir, n: u64) {
        match dir {
            Dir::Up => self.up_bytes.fetch_add(n, Ordering::SeqCst),
            Dir::Down => self.down_bytes.fetch_add(n, Ordering::SeqCst),
        };
    }

    fn add_frame(&self, dir: Dir) {
        match dir {
            Dir::Up => self.up_frames.fetch_add(1, Ordering::SeqCst),
            Dir::Down => self.down_frames.fetch_add(1, Ordering::SeqCst),
        };
    }

    fn snapshot(&self) -> Meter {
        Meter {
            up_bytes: self.up_bytes.load(Ordering::SeqCst),
            down_bytes: self.down_bytes.load(Ordering::SeqCst),
            up_frames: self.up_frames.load(Ordering::SeqCst),
            down_frames: self.down_frames.load(Ordering::SeqCst),
        }
    }
}

/// A point-in-time copy of a [`LinkMeter`]; subtract two for a window.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Meter {
    pub up_bytes: u64,
    pub down_bytes: u64,
    pub up_frames: u64,
    pub down_frames: u64,
}

impl std::ops::Sub for Meter {
    type Output = Meter;
    fn sub(self, rhs: Meter) -> Meter {
        Meter {
            up_bytes: self.up_bytes - rhs.up_bytes,
            down_bytes: self.down_bytes - rhs.down_bytes,
            up_frames: self.up_frames - rhs.up_frames,
            down_frames: self.down_frames - rhs.down_frames,
        }
    }
}

impl Meter {
    pub fn bytes(&self) -> u64 {
        self.up_bytes + self.down_bytes
    }

    pub fn frames(&self) -> u64 {
        self.up_frames + self.down_frames
    }
}

/// Live controls of one accepted socket.
struct Conn {
    shape: Mutex<LinkShape>,
    stall_up: watch::Sender<Option<Instant>>,
    stall_down: watch::Sender<Option<Instant>>,
    /// The connection's own meter until the handshake names its link, then
    /// the link's (see [`Conn::attach`]).
    meter: Mutex<Arc<LinkMeter>>,
    /// Bytes this connection carried per direction (for `drop_after`).
    sent_up: AtomicU64,
    sent_down: AtomicU64,
    kill: watch::Sender<bool>,
}

impl Conn {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            shape: Mutex::new(LinkShape::default()),
            stall_up: watch::channel(None).0,
            stall_down: watch::channel(None).0,
            meter: Mutex::new(Arc::default()),
            sent_up: AtomicU64::new(0),
            sent_down: AtomicU64::new(0),
            kill: watch::channel(false).0,
        })
    }

    /// Count this connection on `link` from now on, handshake bytes included.
    fn attach(&self, link: &Arc<LinkMeter>) {
        let mut meter = self.meter.lock().expect("lock");
        let before = meter.snapshot();
        link.up_bytes.fetch_add(before.up_bytes, Ordering::SeqCst);
        link.down_bytes
            .fetch_add(before.down_bytes, Ordering::SeqCst);
        *meter = link.clone();
    }

    fn shape(&self, dir: Dir) -> Shape {
        self.shape.lock().expect("lock").get(dir)
    }

    fn stall(&self, dir: Dir) -> &watch::Sender<Option<Instant>> {
        match dir {
            Dir::Up => &self.stall_up,
            Dir::Down => &self.stall_down,
        }
    }

    fn sent(&self, dir: Dir) -> &AtomicU64 {
        match dir {
            Dir::Up => &self.sent_up,
            Dir::Down => &self.sent_down,
        }
    }
}

const SHAPER_CHUNK: usize = 16 * 1024;
/// Chunks a direction may hold between its reader and its timed writer — the
/// bottleneck queue (64 × 16 KiB = 1 MiB).
const SHAPER_QUEUE: usize = 64;

/// Copy `from` → `to` through `conn`'s shape for `dir`, metering what passes.
fn spawn_shaped<R, W>(mut from: R, mut to: W, conn: Arc<Conn>, dir: Dir)
where
    R: AsyncRead + Unpin + Send + 'static,
    W: AsyncWrite + Unpin + Send + 'static,
{
    let (tx, mut rx) = mpsc::channel::<(Vec<u8>, Instant)>(SHAPER_QUEUE);
    let reader_conn = conn.clone();
    let mut kill = conn.kill.subscribe();
    tokio::spawn(async move {
        // Serialization: a chunk finishes `len / rate` after the previous one.
        let mut last_finish = Instant::now();
        loop {
            let mut buf = vec![0u8; SHAPER_CHUNK];
            let n = tokio::select! {
                n = from.read(&mut buf) => match n {
                    Ok(0) | Err(_) => break,
                    Ok(n) => n,
                },
                _ = kill.changed() => break,
            };
            buf.truncate(n);
            let shape = reader_conn.shape(dir);
            let now = Instant::now();
            let serialize = shape
                .bytes_per_sec
                .map(|rate| Duration::from_secs_f64(n as f64 / rate.max(1) as f64))
                .unwrap_or_default();
            last_finish = last_finish.max(now) + serialize;
            if tx.send((buf, last_finish + shape.delay)).await.is_err() {
                break;
            }
        }
    });
    let mut kill = conn.kill.subscribe();
    tokio::spawn(async move {
        let mut stall = conn.stall(dir).subscribe();
        loop {
            let (chunk, release) = tokio::select! {
                next = rx.recv() => match next {
                    Some(next) => next,
                    None => break,
                },
                _ = kill.changed() => break,
            };
            tokio::time::sleep_until(release).await;
            loop {
                let until = *stall.borrow_and_update();
                match until {
                    Some(at) if at > Instant::now() => tokio::select! {
                        _ = tokio::time::sleep_until(at) => {}
                        _ = stall.changed() => {}
                    },
                    _ => break,
                }
            }
            let shape = conn.shape(dir);
            let sent = conn.sent(dir).load(Ordering::SeqCst);
            let (chunk, last) = match shape.drop_after {
                Some(limit) if sent + chunk.len() as u64 >= limit => {
                    let keep = limit.saturating_sub(sent) as usize;
                    (&chunk[..keep], true)
                }
                _ => (&chunk[..], false),
            };
            if !chunk.is_empty() {
                if to.write_all(chunk).await.is_err() {
                    break;
                }
                conn.sent(dir)
                    .fetch_add(chunk.len() as u64, Ordering::SeqCst);
                // Under the meter lock, so `attach` never loses a chunk.
                conn.meter
                    .lock()
                    .expect("lock")
                    .add_bytes(dir, chunk.len() as u64);
            }
            if last {
                let _ = conn.kill.send(true);
                break;
            }
        }
        let _ = to.shutdown().await;
        // Either half ending ends the whole connection, like a reset socket.
        let _ = conn.kill.send(true);
    });
}

// ---------------------------------------------------------------------------
// Fake relay (the DO semantics, in-memory)
// ---------------------------------------------------------------------------

enum Out {
    Frame(Vec<u8>),
    Text(String),
    Close,
}

#[derive(Default)]
pub struct RelayState {
    pub nudge_acks: Vec<serde_json::Value>,
    host: Option<mpsc::UnboundedSender<Out>>,
    clients: HashMap<String, mpsc::UnboundedSender<Out>>,
    /// Zombie-path simulation: the host stays "connected" (no bounce) but
    /// client→host frames vanish — the 2026-08-19 dead edge↔host leg.
    blackhole_host_bound: bool,
    /// Old-host simulation: echo frames vanish in both directions.
    drop_echo: bool,
    shapes: HashMap<String, LinkShape>,
    meters: HashMap<String, Arc<LinkMeter>>,
    conns: HashMap<String, Arc<Conn>>,
    /// Host sockets accepted so far (one per host session).
    host_joins: usize,
    /// When each text `"ping"` from a host arrived (the DO stamps its
    /// host-liveness clock from these).
    pub host_pings: Vec<Instant>,
}

pub struct FakeRelay {
    pub port: u16,
    pub state: Arc<Mutex<RelayState>>,
    task: tokio::task::JoinHandle<()>,
    client_joins: Arc<AtomicUsize>,
}

impl Drop for FakeRelay {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl FakeRelay {
    pub async fn start() -> FakeRelay {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let port = listener.local_addr().expect("addr").port();
        let state = Arc::new(Mutex::new(RelayState::default()));
        let client_joins = Arc::new(AtomicUsize::new(0));
        let accept_state = state.clone();
        let joins = client_joins.clone();
        let task = tokio::spawn(async move {
            loop {
                let Ok((stream, _)) = listener.accept().await else {
                    break;
                };
                let _ = stream.set_nodelay(true);
                tokio::spawn(accept_shaped(stream, accept_state.clone(), joins.clone()));
            }
        });
        FakeRelay {
            port,
            state,
            task,
            client_joins,
        }
    }

    pub fn edge_url(&self) -> String {
        format!("http://127.0.0.1:{}", self.port)
    }

    pub fn host_connected(&self) -> bool {
        self.state.lock().expect("lock").host.is_some()
    }

    pub async fn wait_host_connected(&self) {
        wait_until(|| self.host_connected()).await;
    }

    /// Client WebSocket joins accepted so far (one per dial).
    pub fn client_joins(&self) -> usize {
        self.client_joins.load(Ordering::SeqCst)
    }

    /// Host sessions accepted so far.
    pub fn host_joins(&self) -> usize {
        self.state.lock().expect("lock").host_joins
    }

    /// Arrival times of the host's text pings.
    pub fn host_pings(&self) -> Vec<Instant> {
        self.state.lock().expect("lock").host_pings.clone()
    }

    /// Swallow client→host frames while keeping the host registered — the
    /// zombie relay path (client↔edge healthy, edge↔host dead).
    pub fn set_blackhole_host_bound(&self, on: bool) {
        self.state.lock().expect("lock").blackhole_host_bound = on;
    }

    /// Drop echo frames both ways, as a host from before the echo did.
    pub fn set_drop_echo(&self, on: bool) {
        self.state.lock().expect("lock").drop_echo = on;
    }

    /// Shape link `key` ([`HOST`] or a client `connId`): its live connection
    /// now, and every later connection with that key.
    pub fn shape(&self, key: &str, shape: LinkShape) {
        let mut state = self.state.lock().expect("lock");
        state.shapes.insert(key.to_string(), shape);
        if let Some(conn) = state.conns.get(key) {
            *conn.shape.lock().expect("lock") = shape;
        }
    }

    /// Hold every byte of link `key` in `dir` for `duration` from now.
    pub fn stall(&self, key: &str, dir: Dir, duration: Duration) {
        let state = self.state.lock().expect("lock");
        let conn = state.conns.get(key).expect("no such link");
        let _ = conn.stall(dir).send(Some(Instant::now() + duration));
    }

    /// Close link `key`'s live connection now, like a reset socket.
    pub fn reset(&self, key: &str) {
        let state = self.state.lock().expect("lock");
        if let Some(conn) = state.conns.get(key) {
            let _ = conn.kill.send(true);
        }
    }

    /// Counters for link `key`, summed over its connections.
    pub fn meter(&self, key: &str) -> Meter {
        let state = self.state.lock().expect("lock");
        state
            .meters
            .get(key)
            .map(|meter| meter.snapshot())
            .unwrap_or_default()
    }

    /// Deliver a nudge frame to the connected host (the DO's /nudge live path).
    pub fn nudge(&self, chat_id: &str) {
        self.nudge_receipt(chat_id, None);
    }

    pub fn nudge_receipt(&self, chat_id: &str, token: Option<&str>) {
        let header = DeviceFrameHeader::new(chat_id, NUDGE_KIND);
        let payload = serde_json::json!({ "chatId": chat_id, "token": token }).to_string();
        let frame = encode_device_frame(&header, payload.as_bytes()).expect("encode nudge");
        let state = self.state.lock().expect("lock");
        state
            .host
            .as_ref()
            .expect("host connected")
            .send(Out::Frame(frame))
            .expect("send");
    }

    /// A client that joins `device_id`'s room as `conn_id` and never reads
    /// its socket: the relay's writes to it back up in the kernel and then
    /// in the relay's per-client queue.
    pub async fn non_reading_client(&self, device_id: &str, conn_id: &str) -> NonReadingClient {
        let url = device_room_ws_url(&self.edge_url(), device_id, "client", Some(conn_id), "t");
        let tcp = TcpStream::connect(("127.0.0.1", self.port))
            .await
            .expect("connect");
        let (ws, _) = tokio_tungstenite::client_async(url, tcp)
            .await
            .expect("handshake");
        let (sink, stream) = ws.split();
        NonReadingClient {
            sink,
            _stream: stream,
            next_id: AtomicU64::new(1_000_000),
        }
    }
}

type ClientWs = tokio_tungstenite::WebSocketStream<TcpStream>;

/// See [`FakeRelay::non_reading_client`].
pub struct NonReadingClient {
    sink: futures::stream::SplitSink<ClientWs, WsMessage>,
    _stream: futures::stream::SplitStream<ClientWs>,
    next_id: AtomicU64,
}

impl NonReadingClient {
    /// Send one ndjson RPC request (`{"id","method","params"}`) to the host.
    pub async fn request(&mut self, method: &str, params: serde_json::Value) {
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        let line = serde_json::json!({ "id": id, "method": method, "params": params }).to_string();
        let frame = encode_device_frame(&DeviceFrameHeader::new("rpc", "rpc"), line.as_bytes())
            .expect("encode");
        self.sink
            .send(WsMessage::Binary(frame))
            .await
            .expect("send");
    }
}

fn relay_error(code: &str) -> Vec<u8> {
    serde_json::json!({ "error": code })
        .to_string()
        .into_bytes()
}

/// Accept one TCP socket behind a shaper, then serve it as the DO would.
async fn accept_shaped(
    tcp: TcpStream,
    state: Arc<Mutex<RelayState>>,
    client_joins: Arc<AtomicUsize>,
) {
    // The meter is attached to its link key once the handshake names it.
    let conn = Conn::new();
    let (relay_end, shaper_end) = tokio::io::duplex(256 * 1024);
    let (tcp_read, tcp_write) = tcp.into_split();
    let (shaper_read, shaper_write) = tokio::io::split(shaper_end);
    spawn_shaped(tcp_read, shaper_write, conn.clone(), Dir::Up);
    spawn_shaped(shaper_read, tcp_write, conn.clone(), Dir::Down);
    handle_socket(relay_end, state, conn, client_joins).await;
}

async fn handle_socket(
    stream: tokio::io::DuplexStream,
    state: Arc<Mutex<RelayState>>,
    conn: Arc<Conn>,
    client_joins: Arc<AtomicUsize>,
) {
    let mut uri = String::new();
    let ws =
        match tokio_tungstenite::accept_hdr_async(stream, |req: &WsRequest, res: WsResponse| {
            uri = req.uri().to_string();
            Ok(res)
        })
        .await
        {
            Ok(ws) => ws,
            Err(_) => return,
        };
    let query: HashMap<String, String> = uri
        .split_once('?')
        .map(|(_, q)| q)
        .unwrap_or("")
        .split('&')
        .filter_map(|kv| kv.split_once('='))
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
    let is_host = query.get("role").map(String::as_str) == Some("host");
    let conn_id = query
        .get("connId")
        .cloned()
        .unwrap_or_else(|| "anon".into());
    let key = if is_host {
        HOST.to_string()
    } else {
        conn_id.clone()
    };

    let (mut sink, mut ws_stream) = ws.split();
    let (tx, mut rx) = mpsc::unbounded_channel::<Out>();
    let meter = {
        let mut st = state.lock().expect("lock");
        if let Some(shape) = st.shapes.get(&key) {
            *conn.shape.lock().expect("lock") = *shape;
        }
        let meter = st.meters.entry(key.clone()).or_default().clone();
        conn.attach(&meter);
        st.conns.insert(key.clone(), conn.clone());
        if is_host {
            // One live host socket: close any predecessor (backend restart / supersede).
            if let Some(old) = st.host.take() {
                let _ = old.send(Out::Close);
            }
            st.host = Some(tx.clone());
            st.host_joins += 1;
        } else {
            client_joins.fetch_add(1, Ordering::SeqCst);
            st.clients.insert(conn_id.clone(), tx.clone());
        }
        meter
    };
    let writer_meter = meter.clone();
    let writer = tokio::spawn(async move {
        while let Some(out) = rx.recv().await {
            let message = match out {
                Out::Frame(bytes) => WsMessage::Binary(bytes),
                Out::Text(text) => WsMessage::Text(text),
                Out::Close => {
                    let _ = sink.send(WsMessage::Close(None)).await;
                    break;
                }
            };
            writer_meter.add_frame(Dir::Down);
            if sink.send(message).await.is_err() {
                break;
            }
        }
    });

    while let Some(message) = ws_stream.next().await {
        let bytes = match message {
            Ok(WsMessage::Binary(bytes)) => {
                meter.add_frame(Dir::Up);
                bytes
            }
            Ok(WsMessage::Text(text)) => {
                meter.add_frame(Dir::Up);
                // The DO's hibernation-safe auto-response pair.
                if text == "ping" {
                    if is_host {
                        state.lock().expect("lock").host_pings.push(Instant::now());
                    }
                    let _ = tx.send(Out::Text("pong".into()));
                }
                continue;
            }
            Ok(WsMessage::Close(_)) | Err(_) => break,
            Ok(_) => {
                meter.add_frame(Dir::Up);
                continue;
            }
        };
        let Ok((header, payload)) = decode_device_frame(&bytes) else {
            break;
        };
        let st = state.lock().expect("lock");
        if st.drop_echo && header.k == ECHO_KIND {
            continue;
        }
        if !is_host {
            if st.blackhole_host_bound {
                continue; // zombie path: frame vanishes, no bounce
            }
            match &st.host {
                Some(host) => {
                    let mut routed = DeviceFrameHeader::new(header.s, header.k);
                    routed.from = Some(conn_id.clone());
                    let _ = host.send(Out::Frame(
                        encode_device_frame(&routed, &payload).expect("encode"),
                    ));
                }
                None => {
                    let bounce = DeviceFrameHeader::new(header.s, RELAY_KIND);
                    let _ = tx.send(Out::Frame(
                        encode_device_frame(&bounce, &relay_error(HOST_OFFLINE)).expect("encode"),
                    ));
                }
            }
            continue;
        }
        drop(st);
        if header.k == "nudgeAck" {
            state
                .lock()
                .expect("lock")
                .nudge_acks
                .push(serde_json::from_slice(&payload).unwrap());
            continue;
        }
        // Host frame: route by `to`.
        let Some(to) = header.to else { continue };
        let st = state.lock().expect("lock");
        match st.clients.get(&to) {
            Some(client) => {
                let stripped = DeviceFrameHeader::new(header.s, header.k);
                let _ = client.send(Out::Frame(
                    encode_device_frame(&stripped, &payload).expect("encode"),
                ));
            }
            None => {
                let bounce = DeviceFrameHeader::new(header.s, RELAY_KIND).with_to(to);
                let _ = tx.send(Out::Frame(
                    encode_device_frame(&bounce, &relay_error(CLIENT_GONE)).expect("encode"),
                ));
            }
        }
    }

    // Disconnect bookkeeping (mirrors DeviceRoom.webSocketClose).
    {
        let mut st = state.lock().expect("lock");
        if st.conns.get(&key).is_some_and(|c| Arc::ptr_eq(c, &conn)) {
            st.conns.remove(&key);
        }
        if is_host {
            if st.host.as_ref().is_some_and(|h| h.same_channel(&tx)) {
                st.host = None;
            }
            for client in st.clients.values() {
                let header = DeviceFrameHeader::new("", RELAY_KIND);
                let _ = client.send(Out::Frame(
                    encode_device_frame(&header, &relay_error(HOST_CLOSED)).expect("encode"),
                ));
            }
        } else {
            if st
                .clients
                .get(&conn_id)
                .is_some_and(|c| c.same_channel(&tx))
            {
                st.clients.remove(&conn_id);
            }
            if let Some(host) = &st.host {
                let mut header = DeviceFrameHeader::new("", RELAY_KIND);
                header.from = Some(conn_id.clone());
                let _ = host.send(Out::Frame(
                    encode_device_frame(&header, &relay_error(CLIENT_CLOSED)).expect("encode"),
                ));
            }
        }
    }
    let _ = conn.kill.send(true);
    writer.abort();
}

pub async fn wait_until(mut check: impl FnMut() -> bool) {
    for _ in 0..500 {
        if check() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("condition not reached within 5s");
}
