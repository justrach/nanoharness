//! Bounded WebSocket pump for document sync and device relay sessions.

use futures::{SinkExt, StreamExt};
use std::collections::VecDeque;
use std::future::Future;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::sync::{Notify, mpsc};
#[cfg(test)]
use tokio_tungstenite::WebSocketStream;
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tokio_tungstenite::tungstenite::protocol::frame::{
    Frame,
    coding::{Data, OpCode},
};

mod progress;
pub use progress::{Connection, Progress, ProgressIo};

const PING_INTERVAL: Duration = Duration::from_secs(15);
const SILENCE_LEASE: Duration = Duration::from_secs(45);

// Control frames can pass between fragments even before the peer has the
// complete application message. This exposes a slowly draining TCP buffer
// through returning pongs without changing the application protocol.
const FRAGMENT_BYTES: usize = 4096;

/// Messages up to this size go out whole; larger ones are fragmented with a
/// ping after every fragment.
pub const FRAGMENTED_ABOVE: usize = 4 * FRAGMENT_BYTES;

/// Delivery feedback for fragmented messages. With it, the ping after each
/// fragment carries an 8-byte sequence number; the peer's pong echoes it
/// (RFC 6455 5.5.3), which says every byte written before that ping has
/// crossed the bottleneck. A peer may answer only the newest of several
/// pings, so a pong settles every ping up to its number. The payload is
/// WebSocket control data: no application frame changes.
///
/// A sender uses [`Delivery::unacked_bytes`] to avoid putting more bulk into
/// a slow uplink than it needs, so a later small message is not queued
/// behind it in the network as well as on this host.
#[derive(Default)]
pub struct Delivery {
    state: Mutex<DeliveryState>,
    changed: Notify,
}

#[derive(Default)]
struct DeliveryState {
    next_seq: u64,
    /// Fragment bytes written ahead of the newest ping.
    sent: u64,
    /// Fragment bytes the peer has answered for.
    acked: u64,
    /// (ping sequence, `sent` when that ping went out, when), oldest first:
    /// the pings not answered yet.
    marks: VecDeque<(u64, u64, tokio::time::Instant)>,
    pongs: u64,
}

/// Unanswered pings remembered; older ones are settled by later pongs.
const MAX_MARKS: usize = 1 << 16;
/// A socket whose oldest unanswered numbered ping has waited this long gives
/// no delivery feedback: a peer that never echoes ping payloads, or one that
/// stopped answering while the socket still works. Long enough for a
/// fragment to cross a 2 KiB/s uplink several times.
pub const NO_FEEDBACK_AFTER: Duration = Duration::from_secs(10);

impl Delivery {
    /// Record `bytes` written as one fragment; returns the payload for the
    /// ping that follows it.
    fn mark(&self, bytes: usize) -> Vec<u8> {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.sent += bytes as u64;
        let seq = state.next_seq;
        state.next_seq += 1;
        let sent = state.sent;
        if state.marks.len() == MAX_MARKS {
            state.marks.pop_front();
        }
        state
            .marks
            .push_back((seq, sent, tokio::time::Instant::now()));
        seq.to_le_bytes().to_vec()
    }

    fn answered(&self, payload: &[u8]) {
        let Ok(seq) = <[u8; 8]>::try_from(payload).map(u64::from_le_bytes) else {
            return;
        };
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let mut acked = None;
        while let Some(&(mark, sent, _)) = state.marks.front() {
            if mark > seq {
                break;
            }
            acked = Some(sent);
            state.marks.pop_front();
        }
        if let Some(sent) = acked {
            state.acked = state.acked.max(sent);
            state.pongs += 1;
            drop(state);
            self.changed.notify_one();
        }
    }

    /// Fragment bytes written whose ping the peer has not answered yet.
    pub fn unacked_bytes(&self) -> u64 {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.sent - state.acked
    }

    /// True once the peer has answered a numbered ping on this socket.
    pub fn answers_pings(&self) -> bool {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .pongs
            > 0
    }

    /// Whether [`Self::unacked_bytes`] can be waited on at `now`: nothing is
    /// unanswered, or the oldest unanswered ping is younger than
    /// [`NO_FEEDBACK_AFTER`] (its pong may simply not be back yet). False
    /// for a peer that never answers, and for one that stopped answering:
    /// senders must not wait on feedback that will not come, however many
    /// pongs came before.
    pub fn gives_feedback(&self, now: tokio::time::Instant) -> bool {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        match state.marks.front() {
            Some(&(_, _, at)) => now.saturating_duration_since(at) < NO_FEEDBACK_AFTER,
            None => state.sent == state.acked,
        }
    }

    /// Resolves after the next pong that settles a ping.
    pub async fn changed(&self) {
        self.changed.notified().await;
    }
}

/// When a pump sends its text `"ping"` keepalive.
#[derive(Clone, Debug)]
pub struct Keepalive {
    pub interval: Duration,
    /// `None`: a ping every `interval` whatever else moves (as before).
    /// `Some(gap)`: inbound traffic already proves the link and feeds the
    /// silence lease, so a ping goes only once nothing has arrived for an
    /// interval (and none went in the last interval), and at least once per
    /// `gap` regardless, for a peer that judges this side's liveness by its
    /// pings. An idle link still pings about every `interval`; the lease, and
    /// so how soon a dead link is noticed, is unchanged.
    pub max_gap: Option<Duration>,
    /// While set, no pings at all: the caller's own frames keep the link
    /// alive and draw replies (the relay client's host echo).
    pub off: Option<Arc<std::sync::atomic::AtomicBool>>,
}

impl Keepalive {
    /// A ping every `interval`.
    pub fn fixed(interval: Duration) -> Self {
        Self {
            interval,
            max_gap: None,
            off: None,
        }
    }

    fn tick_every(&self) -> Duration {
        match self.max_gap {
            None => self.interval,
            Some(_) => self.interval / KEEPALIVE_CHECKS,
        }
    }
}

/// Adaptive keepalives look this many times per interval, so a ping is late
/// by at most a tenth of one.
pub const KEEPALIVE_CHECKS: u32 = 10;

/// Whether a ping is due at `now` under `keepalive` (checked
/// [`KEEPALIVE_CHECKS`] times an interval when adaptive, once when fixed).
/// Pure, for tests.
pub fn keepalive_due(
    keepalive: &Keepalive,
    now: tokio::time::Instant,
    last_inbound: tokio::time::Instant,
    last_ping: tokio::time::Instant,
) -> bool {
    if keepalive
        .off
        .as_ref()
        .is_some_and(|off| off.load(std::sync::atomic::Ordering::Relaxed))
    {
        return false;
    }
    let Some(max_gap) = keepalive.max_gap else {
        return true;
    };
    let since_ping = now.saturating_duration_since(last_ping);
    since_ping >= max_gap
        || (now.saturating_duration_since(last_inbound) >= keepalive.interval
            && since_ping >= keepalive.interval)
}

/// The message goes out in fragments (see [`FRAGMENTED_ABOVE`]).
fn is_fragmented(message: &WsMessage) -> bool {
    match message {
        WsMessage::Binary(bytes) => bytes.len() > FRAGMENTED_ABOVE,
        WsMessage::Text(text) => text.len() > FRAGMENTED_ABOVE,
        _ => false,
    }
}

/// Before a fragmented message, under an adaptive keepalive: ping unless
/// one went in the last half interval. A long send then starts with a fresh
/// ping, and the silence a ping-timed peer sees is the send itself.
pub fn ping_before_long(
    keepalive: &Keepalive,
    now: tokio::time::Instant,
    last_ping: tokio::time::Instant,
) -> bool {
    keepalive.max_gap.is_some()
        && !keepalive
            .off
            .as_ref()
            .is_some_and(|off| off.load(std::sync::atomic::Ordering::Relaxed))
        && now.saturating_duration_since(last_ping) >= keepalive.interval / 2
}

/// Where a pump's writer takes its next outgoing value. It asks only when it
/// can write at once, so a scheduler behind it decides at the last moment
/// what goes next. `next` must be cancel-safe: the writer also waits on its
/// keepalive clock and drops the future when that fires.
pub trait Outbox<T>: Send {
    fn next(&mut self) -> impl Future<Output = Option<T>> + Send;
}

impl<T: Send> Outbox<T> for mpsc::Receiver<T> {
    fn next(&mut self) -> impl Future<Output = Option<T>> + Send {
        self.recv()
    }
}

async fn send_message<S>(
    sink: &mut S,
    message: WsMessage,
    delivery: Option<&Delivery>,
) -> Result<(), S::Error>
where
    S: futures::Sink<WsMessage> + Unpin,
{
    let (bytes, kind) = match message {
        WsMessage::Binary(bytes) if bytes.len() > FRAGMENTED_ABOVE => (bytes, Data::Binary),
        WsMessage::Text(text) if text.len() > FRAGMENTED_ABOVE => (text.into_bytes(), Data::Text),
        other => return sink.send(other).await,
    };
    let count = bytes.len().div_ceil(FRAGMENT_BYTES);
    for (index, chunk) in bytes.chunks(FRAGMENT_BYTES).enumerate() {
        let opcode = if index == 0 { kind } else { Data::Continue };
        sink.send(WsMessage::Frame(Frame::message(
            chunk.to_vec(),
            OpCode::Data(opcode),
            index + 1 == count,
        )))
        .await?;
        let payload = delivery.map_or_else(Vec::new, |d| d.mark(chunk.len()));
        sink.send(WsMessage::Ping(payload)).await?;
    }
    Ok(())
}

pub(crate) async fn pump<S, T>(
    ws: Connection<S>,
    out_rx: mpsc::Receiver<T>,
    in_tx: mpsc::Sender<T>,
    encode: fn(T) -> WsMessage,
    decode: fn(WsMessage) -> Option<T>,
) where
    S: AsyncRead + AsyncWrite + Unpin,
    T: Send,
{
    pump_with_timing(
        ws,
        out_rx,
        in_tx,
        encode,
        decode,
        PING_INTERVAL,
        SILENCE_LEASE,
    )
    .await;
}

/// Drive a session's ordered frames with independent reads and writes.
///
/// `lease` bounds byte inactivity during reads/writes and each delivery to the
/// consumer. Expiry closes the entire session: callers must recover using
/// their protocol's cursor or fail pending RPCs, never resume a partial send.
/// Dropping this future or the inbound receiver releases both socket halves.
pub async fn pump_with_timing<S, T>(
    ws: Connection<S>,
    out_rx: mpsc::Receiver<T>,
    in_tx: mpsc::Sender<T>,
    encode: fn(T) -> WsMessage,
    decode: fn(WsMessage) -> Option<T>,
    ping_interval: Duration,
    lease: Duration,
) where
    S: AsyncRead + AsyncWrite + Unpin,
    T: Send,
{
    pump_outbox(
        ws,
        out_rx,
        in_tx,
        encode,
        decode,
        Keepalive::fixed(ping_interval),
        lease,
        None,
    )
    .await;
}

/// [`pump_with_timing`] that takes outgoing values from `out` when it is
/// ready to write one, pings as `keepalive` says, and numbers its fragment
/// pings into `delivery`.
#[allow(clippy::too_many_arguments)]
pub async fn pump_outbox<S, T, O>(
    ws: Connection<S>,
    mut out: O,
    in_tx: mpsc::Sender<T>,
    encode: fn(T) -> WsMessage,
    decode: fn(WsMessage) -> Option<T>,
    keepalive: Keepalive,
    lease: Duration,
    delivery: Option<Arc<Delivery>>,
) where
    S: AsyncRead + AsyncWrite + Unpin,
    O: Outbox<T>,
{
    let progress = ws.progress;
    let (mut sink, mut stream) = ws.socket.split();
    let started = tokio::time::Instant::now();
    let last_inbound = Mutex::new(started);
    // Each direction owns its await points. A full TCP send buffer must not
    // stop reads or silence detection; a full actor inbox must not stop the
    // writer's deadline. Neither future is detached from this session.
    let writer = async {
        let mut ping = tokio::time::interval(keepalive.tick_every());
        ping.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        ping.tick().await;
        let mut last_ping = started;
        loop {
            let frame = tokio::select! {
                frame = out.next() => match frame {
                    Some(value) => encode(value),
                    // Tear down immediately: a close handshake can itself
                    // block on the failed uplink we are trying to release.
                    None => return,
                },
                _ = ping.tick() => {
                    let now = tokio::time::Instant::now();
                    let inbound = *last_inbound.lock().unwrap_or_else(PoisonError::into_inner);
                    if !keepalive_due(&keepalive, now, inbound, last_ping) {
                        continue;
                    }
                    last_ping = now;
                    WsMessage::Text("ping".into())
                }
            };
            // No text ping can go out while a fragmented message is on the
            // wire, so a peer that times this side by its pings would see
            // the whole send as silence: ping first, unless one just went.
            let now = tokio::time::Instant::now();
            let ping_first = is_fragmented(&frame) && ping_before_long(&keepalive, now, last_ping);
            if ping_first {
                last_ping = now;
            }
            let messages = ping_first
                .then(|| WsMessage::Text("ping".into()))
                .into_iter()
                .chain(std::iter::once(frame));
            for frame in messages {
                // Byte progress during a blocked send extends the read grace:
                // the peer cannot answer a frame it has not finished receiving.
                let _writing = progress.writing();
                // Never resume a canceled send on this socket: it may have
                // written only part of a frame. The actor replays unacked data
                // on a fresh connection using its existing deduplication IDs.
                if !matches!(
                    progress
                        .while_progressing(
                            lease,
                            true,
                            send_message(&mut sink, frame, delivery.as_deref()),
                        )
                        .await,
                    Ok(Ok(()))
                ) {
                    tracing::warn!("socket write failed or stopped progressing; reconnecting");
                    return;
                }
            }
        }
    };
    let reader = async {
        loop {
            let frame = match progress
                .while_progressing(lease, false, stream.next())
                .await
            {
                Ok(Some(Ok(WsMessage::Close(_)))) | Ok(None) => return,
                Ok(Some(Ok(frame))) => frame,
                _ => {
                    tracing::warn!("socket read failed or silent past lease; reconnecting");
                    return;
                }
            };
            *last_inbound.lock().unwrap_or_else(PoisonError::into_inner) =
                tokio::time::Instant::now();
            if let (Some(delivery), WsMessage::Pong(payload)) = (&delivery, &frame) {
                delivery.answered(payload);
            }
            if let Some(value) = decode(frame) {
                // Bound backpressure without dropping/reordering a live
                // stream's rows. Disconnect makes the cursor replay them.
                if !matches!(
                    tokio::time::timeout(lease, in_tx.send(value)).await,
                    Ok(Ok(()))
                ) {
                    tracing::warn!("socket consumer closed or stalled; reconnecting");
                    return;
                }
            }
        }
    };
    tokio::select! {
        _ = writer => {},
        _ = reader => {},
        _ = in_tx.closed() => {},
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::DuplexStream;
    use tokio::task::JoinHandle;
    use tokio_tungstenite::tungstenite::protocol::Role;

    struct Harness {
        server: WebSocketStream<DuplexStream>,
        tx: mpsc::Sender<WsMessage>,
        rx: mpsc::Receiver<WsMessage>,
        task: JoinHandle<()>,
    }

    async fn harness() -> Harness {
        // The byte pipe fills inside one frame, deterministically reproducing
        // an uplink that stops accepting bytes. Real WebSocket framing, no OS
        // buffer-size assumptions or unreachable public addresses.
        let (client, server) = tokio::io::duplex(64);
        let (client, progress) = ProgressIo::new(client);
        let client = Connection {
            socket: WebSocketStream::from_raw_socket(client, Role::Client, None).await,
            progress,
        };
        let server = WebSocketStream::from_raw_socket(server, Role::Server, None).await;
        let (tx, out) = mpsc::channel(2);
        let (incoming, rx) = mpsc::channel(1);
        let task = tokio::spawn(pump(
            client,
            out,
            incoming,
            |v| v,
            |v| match v {
                WsMessage::Text(ref text) if text == "pong" => None,
                WsMessage::Text(_) | WsMessage::Binary(_) => Some(v),
                _ => None,
            },
        ));
        Harness {
            server,
            tx,
            rx,
            task,
        }
    }

    async fn stall(h: &Harness) {
        h.tx.send(WsMessage::Binary(vec![7; 4096])).await.unwrap();
        tokio::task::yield_now().await;
    }

    async fn finishes(mut task: JoinHandle<()>, within: Duration) {
        match tokio::time::timeout(within, &mut task).await {
            Ok(result) => result.expect("socket pump panicked"),
            Err(_) => {
                task.abort();
                panic!("socket pump did not terminate within {within:?}");
            }
        }
    }

    #[tokio::test(start_paused = true)]
    async fn unanswered_keepalives_do_not_keep_a_dead_peer_alive() {
        let mut h = harness().await;
        let peer = tokio::spawn(async move { while h.server.next().await.is_some() {} });
        let sender = tokio::spawn(async move {
            loop {
                // Models relay echo traffic as well as the pump's text ping.
                tokio::time::sleep(Duration::from_secs(5)).await;
                if h.tx
                    .send(WsMessage::Binary(b"echo".to_vec()))
                    .await
                    .is_err()
                {
                    return;
                }
            }
        });
        finishes(h.task, SILENCE_LEASE + Duration::from_secs(1)).await;
        sender.abort();
        peer.abort();
    }

    #[tokio::test(start_paused = true)]
    async fn stalled_write_cannot_disable_silence_deadline() {
        let h = harness().await;
        stall(&h).await;
        finishes(h.task, SILENCE_LEASE + Duration::from_secs(1)).await;
    }

    #[tokio::test(start_paused = true)]
    async fn stalled_write_does_not_block_inbound_frames() {
        let mut h = harness().await;
        stall(&h).await;
        h.server.send(WsMessage::Text("ack".into())).await.unwrap();
        let received = tokio::time::timeout(Duration::from_secs(1), h.rx.recv()).await;
        h.task.abort();
        assert_eq!(received.unwrap(), Some(WsMessage::Text("ack".into())));
    }

    #[tokio::test(start_paused = true)]
    async fn dropping_consumer_cancels_a_stalled_write() {
        let h = harness().await;
        stall(&h).await;
        drop(h.rx);
        finishes(h.task, Duration::from_secs(1)).await;
    }

    #[tokio::test(start_paused = true)]
    async fn full_inbound_queue_has_a_deadline() {
        let mut h = harness().await;
        for _ in 0..2 {
            h.server.send(WsMessage::Text("row".into())).await.unwrap();
            tokio::task::yield_now().await;
        }
        finishes(h.task, SILENCE_LEASE + Duration::from_secs(1)).await;
    }

    #[tokio::test(start_paused = true)]
    async fn pongs_do_not_extend_a_stalled_write_forever() {
        let mut h = harness().await;
        stall(&h).await;
        let peer = tokio::spawn(async move {
            loop {
                tokio::time::sleep(Duration::from_secs(5)).await;
                if h.server.send(WsMessage::Text("pong".into())).await.is_err() {
                    return;
                }
            }
        });
        finishes(h.task, SILENCE_LEASE + Duration::from_secs(1)).await;
        peer.abort();
    }

    #[test]
    fn adaptive_keepalive_pings_only_into_silence_and_within_the_gap() {
        let t0 = tokio::time::Instant::now();
        let s = Duration::from_secs;
        let fixed = Keepalive::fixed(s(10));
        assert!(keepalive_due(&fixed, t0 + s(10), t0 + s(9), t0));
        let adaptive = Keepalive {
            interval: s(10),
            max_gap: Some(s(30)),
            off: None,
        };
        // Traffic arrived within the interval: no ping.
        assert!(!keepalive_due(&adaptive, t0 + s(12), t0 + s(5), t0));
        // An interval of silence, and no ping in it: ping.
        assert!(keepalive_due(&adaptive, t0 + s(15), t0 + s(5), t0));
        // A ping is already out within the interval: wait for its answer.
        assert!(!keepalive_due(&adaptive, t0 + s(15), t0 + s(5), t0 + s(8)));
        // However busy the link, ping once per gap.
        assert!(keepalive_due(&adaptive, t0 + s(30), t0 + s(29), t0));
        let off = Arc::new(std::sync::atomic::AtomicBool::new(true));
        let silenced = Keepalive {
            off: Some(off),
            ..adaptive
        };
        assert!(!keepalive_due(&silenced, t0 + s(60), t0, t0));
    }

    /// A peer that answered pings and then stops while the socket still
    /// works must not hold every bulk frame on the gate for good.
    #[test]
    fn pongs_that_stop_coming_stop_counting_as_feedback() {
        let delivery = Delivery::default();
        let first = delivery.mark(FRAGMENT_BYTES);
        delivery.answered(&first);
        assert!(delivery.answers_pings());
        for _ in 0..3 {
            delivery.mark(FRAGMENT_BYTES);
        }
        let now = tokio::time::Instant::now();
        assert!(delivery.gives_feedback(now), "a pong may still come");
        assert!(
            !delivery.gives_feedback(now + NO_FEEDBACK_AFTER),
            "no pong for {NO_FEEDBACK_AFTER:?} with bytes unanswered is no feedback"
        );
        assert_eq!(delivery.unacked_bytes(), 3 * FRAGMENT_BYTES as u64);
    }

    #[test]
    fn delivery_counts_bytes_until_their_ping_is_answered() {
        let delivery = Delivery::default();
        let now = tokio::time::Instant::now();
        assert!(!delivery.answers_pings());
        assert!(delivery.gives_feedback(now), "nothing unanswered");
        let pings: Vec<Vec<u8>> = (0..4).map(|_| delivery.mark(FRAGMENT_BYTES)).collect();
        let now = tokio::time::Instant::now();
        assert_eq!(delivery.unacked_bytes(), 4 * FRAGMENT_BYTES as u64);
        assert!(
            delivery.gives_feedback(now),
            "the first pong may still come"
        );
        assert!(
            !delivery.gives_feedback(now + NO_FEEDBACK_AFTER),
            "a peer silent this long never answers"
        );
        delivery.answered(&pings[0]);
        assert!(delivery.answers_pings());
        assert_eq!(delivery.unacked_bytes(), 3 * FRAGMENT_BYTES as u64);
        // A peer may answer only the newest ping: it settles the older ones.
        delivery.answered(&pings[3]);
        assert_eq!(delivery.unacked_bytes(), 0);
        // Repeated, stale and foreign pongs change nothing.
        delivery.answered(&pings[1]);
        delivery.answered(b"");
        delivery.answered(b"pong");
        assert_eq!(delivery.unacked_bytes(), 0);
    }

    #[tokio::test(start_paused = true)]
    async fn numbered_fragment_pings_come_back_as_delivery() {
        let (client, server) = tokio::io::duplex(1024 * 1024);
        let (client, progress) = ProgressIo::new(client);
        let client = Connection {
            socket: WebSocketStream::from_raw_socket(client, Role::Client, None).await,
            progress,
        };
        let mut server = WebSocketStream::from_raw_socket(server, Role::Server, None).await;
        let (tx, out) = mpsc::channel(1);
        let (incoming, _rx) = mpsc::channel(1);
        let delivery = Arc::new(Delivery::default());
        let task = tokio::spawn(pump_outbox(
            client,
            out,
            incoming,
            |v| v,
            |_| None::<WsMessage>,
            Keepalive::fixed(PING_INTERVAL),
            SILENCE_LEASE,
            Some(delivery.clone()),
        ));
        let message = vec![7u8; 10 * FRAGMENT_BYTES];
        tx.send(WsMessage::Binary(message.clone())).await.unwrap();
        // tungstenite answers each ping with its payload as it keeps reading.
        let (got, received) = tokio::sync::oneshot::channel();
        let peer = tokio::spawn(async move {
            let mut got = Some(got);
            while let Some(Ok(frame)) = server.next().await {
                if let WsMessage::Binary(bytes) = frame
                    && let Some(got) = got.take()
                {
                    let _ = got.send(bytes);
                }
            }
        });
        assert_eq!(received.await.unwrap(), message);
        tokio::time::timeout(Duration::from_secs(1), async {
            while delivery.unacked_bytes() > 0 {
                delivery.changed().await;
            }
        })
        .await
        .expect("every fragment's ping answered");
        assert!(delivery.answers_pings());
        task.abort();
        peer.abort();
    }

    #[tokio::test(start_paused = true)]
    async fn slow_healthy_link_preserves_text_and_binary_order() {
        let mut h = harness().await;
        let peer = tokio::spawn(async move {
            while let Some(Ok(frame)) = h.server.next().await {
                tokio::time::sleep(Duration::from_secs(2)).await;
                let reply = match frame {
                    WsMessage::Text(ref text) if text == "ping" => WsMessage::Text("pong".into()),
                    other => other,
                };
                if h.server.send(reply).await.is_err() {
                    break;
                }
            }
        });
        let started = tokio::time::Instant::now();
        for i in 0..30 {
            let frame = if i % 2 == 0 {
                WsMessage::Text(format!("row-{i}"))
            } else {
                WsMessage::Binary(vec![i; 8])
            };
            h.tx.send(frame.clone()).await.unwrap();
            assert_eq!(
                tokio::time::timeout(Duration::from_secs(10), h.rx.recv())
                    .await
                    .unwrap(),
                Some(frame)
            );
        }
        assert!(started.elapsed() > SILENCE_LEASE);
        drop(h.tx);
        finishes(h.task, Duration::from_secs(1)).await;
        peer.abort();
    }
}

#[cfg(test)]
mod reliability_tests;
