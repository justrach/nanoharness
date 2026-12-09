//! The host relay's outgoing queue (docs/transport-reliability.md, "Relay
//! scheduling").
//!
//! Every client's replies leave the host on one socket. A single FIFO made a
//! small reply wait behind every bulk reply queued ahead of it, for any
//! client. Frames now wait in lanes:
//!
//! - **control** (echo replies, nudge acknowledgements, relay errors) go
//!   first;
//! - **interactive** frames (up to [`INTERACTIVE_MAX`] bytes, which the socket
//!   sends whole) go next;
//! - **bulk** frames (larger, sent fragmented) go last, one logical stream
//!   after another in turn.
//!
//! A logical stream is one RPC id to one client connection. Frames of one
//! stream never pass each other: a stream's small frame queued behind its own
//! bulk frame waits for it. Bulk is never starved: after
//! [`INTERACTIVE_BURST`] interactive bytes sent while a bulk frame was ready,
//! the bulk frame goes next.
//!
//! The queue is bounded in bytes per lane, not in frames: a producer waits
//! while its lane holds its budget. Control frames never wait (the socket
//! reader sends them); past [`CONTROL_MAX`] queued, new ones are dropped, and
//! their senders retry (echoes repeat, the relay re-sends nudges).
//!
//! A bulk frame starts only once the bulk bytes already written are within
//! [`BULK_LOOKAHEAD`] of delivered, read from the socket's ping/pong feedback
//! ([`harness_sync::socket::Delivery`]). Otherwise the writer could fill a
//! slow uplink's buffers with queued bulk, and a small reply written a moment
//! later would wait behind all of it in the network. The gate never holds a
//! frame longer than [`BULK_GATE_MAX_WAIT`], and a peer that has not answered
//! a numbered ping within `NO_FEEDBACK_AFTER` gets no gate at all.
//!
//! What this cannot fix: a WebSocket message, once started, cannot be
//! interleaved with another. A small reply still waits for the one bulk
//! message in progress. Splitting large replies needs a wire change; its
//! design is in docs/transport-reliability.md.

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use harness_sync::socket::{Delivery, FRAGMENTED_ABOVE, Outbox};
use tokio::sync::Notify;
use tokio::time::Instant;

/// Data frames up to this size are interactive: the socket sends them whole.
pub(crate) const INTERACTIVE_MAX: usize = FRAGMENTED_ABOVE;
/// Queued bulk bytes before bulk producers wait.
pub(crate) const BULK_BUDGET: usize = 4 * 1024 * 1024;
/// Queued interactive bytes before interactive producers wait.
pub(crate) const INTERACTIVE_BUDGET: usize = 1024 * 1024;
/// Queued control frames before new ones are dropped.
pub(crate) const CONTROL_MAX: usize = 1024;
/// Interactive bytes sent while a bulk frame was ready before it gets a turn.
pub(crate) const INTERACTIVE_BURST: usize = 256 * 1024;
/// Unanswered bulk bytes in the network before the next bulk frame waits.
pub(crate) const BULK_LOOKAHEAD: u64 = 64 * 1024;
/// Longest a bulk frame waits on delivery feedback before going anyway.
pub(crate) const BULK_GATE_MAX_WAIT: Duration = Duration::from_secs(2);

/// One logical stream: an RPC id to a client connection. Frames whose id
/// cannot be read share their connection's `None` stream.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub(crate) struct StreamKey {
    to: String,
    id: Option<u64>,
}

impl StreamKey {
    pub(crate) fn new(to: impl Into<String>, id: Option<u64>) -> Self {
        Self { to: to.into(), id }
    }

    /// The stream of an RPC server frame for `to`: server frames are JSON
    /// objects whose first key is `id` (`server.rs` `OutgoingServerFrame`).
    pub(crate) fn of_rpc(to: impl Into<String>, json: &[u8]) -> Self {
        Self::new(to, rpc_frame_id(json))
    }
}

/// The `id` of a JSON frame that starts `{"id":<digits>`.
pub(crate) fn rpc_frame_id(json: &[u8]) -> Option<u64> {
    let rest = json.strip_prefix(br#"{"id":"#)?;
    let digits = rest.iter().take_while(|b| b.is_ascii_digit()).count();
    if digits == 0 {
        return None;
    }
    std::str::from_utf8(&rest[..digits]).ok()?.parse().ok()
}

fn is_bulk(frame: &[u8]) -> bool {
    frame.len() > INTERACTIVE_MAX
}

/// The queue state, and the pure scheduling rule ([`Lanes::pick`]).
#[derive(Default)]
pub(crate) struct Lanes {
    control: VecDeque<Vec<u8>>,
    /// Control frames that must follow every queued frame to one
    /// connection (a connection's closing error), as (connection, frame).
    finals: VecDeque<(String, Vec<u8>)>,
    streams: HashMap<StreamKey, VecDeque<Vec<u8>>>,
    /// Streams holding frames, in turn order.
    order: VecDeque<StreamKey>,
    interactive_bytes: usize,
    bulk_bytes: usize,
    /// Interactive bytes sent since a waiting bulk frame last had a turn.
    burst: usize,
}

impl Lanes {
    /// Queue a control frame; false if the control lane is full.
    pub(crate) fn push_control(&mut self, frame: Vec<u8>) -> bool {
        if self.control.len() >= CONTROL_MAX {
            return false;
        }
        self.control.push_back(frame);
        true
    }

    /// Queue a frame to go to `to` after every frame queued for it so far;
    /// false if the control lane is full.
    pub(crate) fn push_after_conn(&mut self, to: &str, frame: Vec<u8>) -> bool {
        if self.control.len() + self.finals.len() >= CONTROL_MAX {
            return false;
        }
        self.finals.push_back((to.to_string(), frame));
        true
    }

    /// Room for a data frame of `len` bytes in its lane. A lane under its
    /// budget takes one more frame of any size.
    pub(crate) fn has_room(&self, len: usize) -> bool {
        if len > INTERACTIVE_MAX {
            self.bulk_bytes < BULK_BUDGET
        } else {
            self.interactive_bytes < INTERACTIVE_BUDGET
        }
    }

    pub(crate) fn push_data(&mut self, key: StreamKey, frame: Vec<u8>) {
        if is_bulk(&frame) {
            self.bulk_bytes += frame.len();
        } else {
            self.interactive_bytes += frame.len();
        }
        let queue = self.streams.entry(key.clone()).or_default();
        if queue.is_empty() {
            self.order.push_back(key);
        }
        queue.push_back(frame);
    }

    /// A bulk frame heads some stream.
    fn bulk_waiting(&self) -> bool {
        self.order
            .iter()
            .any(|key| self.streams[key].front().is_some_and(|f| is_bulk(f)))
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.control.is_empty() && self.finals.is_empty() && self.order.is_empty()
    }

    /// The next frame to write, or `None` if nothing may go now. Bulk goes
    /// only while `bulk_gate_open`.
    pub(crate) fn pick(&mut self, bulk_gate_open: bool) -> Option<Vec<u8>> {
        if let Some(frame) = self.control.pop_front() {
            return Some(frame);
        }
        // A connection's last frame goes once nothing else waits for it.
        if let Some(at) = self
            .finals
            .iter()
            .position(|(to, _)| !self.order.iter().any(|key| &key.to == to))
        {
            return self.finals.remove(at).map(|(_, frame)| frame);
        }
        let head = |lanes: &Self, bulk: bool| {
            lanes.order.iter().position(|key| {
                lanes.streams[key]
                    .front()
                    .is_some_and(|f| is_bulk(f) == bulk)
            })
        };
        let interactive = head(self, false);
        let bulk = head(self, true);
        let bulk_turn = bulk_gate_open
            && bulk.is_some()
            && (interactive.is_none() || self.burst >= INTERACTIVE_BURST);
        let (at, bulk_frame) = match (interactive, bulk) {
            (_, Some(at)) if bulk_turn => (at, true),
            (Some(at), _) => (at, false),
            _ => return None,
        };
        let key = self.order.remove(at).expect("stream in order");
        let queue = self.streams.get_mut(&key).expect("queued stream");
        let frame = queue.pop_front().expect("stream has a frame");
        if queue.is_empty() {
            self.streams.remove(&key);
        } else {
            // Round robin: the stream's next frame waits for the others.
            self.order.push_back(key);
        }
        if bulk_frame {
            self.bulk_bytes -= frame.len();
            self.burst = 0;
        } else {
            self.interactive_bytes -= frame.len();
            if bulk.is_some() {
                self.burst += frame.len();
            }
        }
        Some(frame)
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

struct State {
    lanes: Lanes,
    closed: bool,
    /// Since when a bulk frame has waited on the delivery gate.
    gate_since: Option<Instant>,
}

/// One host session's outgoing queue. Producers hold the `Arc`; the socket
/// writer reads it through an [`OutboxReader`], whose drop closes it.
pub(crate) struct HostOutbox {
    state: Mutex<State>,
    /// A frame arrived (one consumer: notify_one keeps a permit).
    readable: Notify,
    /// A lane gained room or the queue closed (many producers).
    writable: Notify,
    delivery: Option<Arc<Delivery>>,
}

/// The queue closed: the session's socket is gone.
#[derive(Debug)]
pub(crate) struct Closed;

impl HostOutbox {
    pub(crate) fn new(delivery: Option<Arc<Delivery>>) -> Arc<Self> {
        Arc::new(Self {
            state: Mutex::new(State {
                lanes: Lanes::default(),
                closed: false,
                gate_since: None,
            }),
            readable: Notify::new(),
            writable: Notify::new(),
            delivery,
        })
    }

    /// Queue a control frame without waiting. False if it was dropped (full
    /// control lane or closed queue).
    pub(crate) fn control(&self, frame: Vec<u8>) -> bool {
        let mut state = lock(&self.state);
        if state.closed {
            return false;
        }
        let queued = state.lanes.push_control(frame);
        drop(state);
        if queued {
            self.readable.notify_one();
        } else {
            tracing::warn!("device-room: control lane full; dropping a control frame");
        }
        queued
    }

    /// Queue `frame` for connection `to` after every frame already queued
    /// for it, without waiting. False if it was dropped.
    pub(crate) fn after_conn(&self, to: &str, frame: Vec<u8>) -> bool {
        let mut state = lock(&self.state);
        if state.closed {
            return false;
        }
        let queued = state.lanes.push_after_conn(to, frame);
        drop(state);
        if queued {
            self.readable.notify_one();
        } else {
            tracing::warn!("device-room: control lane full; dropping a closing frame");
        }
        queued
    }

    /// Queue a data frame of stream `key`, waiting while its lane is full.
    pub(crate) async fn data(&self, key: StreamKey, frame: Vec<u8>) -> Result<(), Closed> {
        loop {
            let room = self.writable.notified();
            tokio::pin!(room);
            room.as_mut().enable();
            {
                let mut state = lock(&self.state);
                if state.closed {
                    return Err(Closed);
                }
                if state.lanes.has_room(frame.len()) {
                    state.lanes.push_data(key, frame);
                    drop(state);
                    self.readable.notify_one();
                    return Ok(());
                }
            }
            room.await;
        }
    }

    pub(crate) fn close(&self) {
        lock(&self.state).closed = true;
        self.writable.notify_waiters();
        self.readable.notify_one();
    }

    /// Bulk may start: no feedback to wait for, little enough unanswered,
    /// or the frame has waited long enough.
    fn gate_open(&self, state: &mut State, now: Instant) -> bool {
        let Some(delivery) = &self.delivery else {
            return true;
        };
        if !delivery.gives_feedback(now) || delivery.unacked_bytes() <= BULK_LOOKAHEAD {
            state.gate_since = None;
            return true;
        }
        let since = *state.gate_since.get_or_insert(now);
        now.duration_since(since) >= BULK_GATE_MAX_WAIT
    }

    /// The next frame for the socket writer; `None` once closed and empty.
    /// Cancel-safe: a frame is taken only in the poll that returns it.
    async fn next_frame(&self) -> Option<Vec<u8>> {
        loop {
            let gate_deadline = {
                let mut state = lock(&self.state);
                let now = Instant::now();
                let open = !state.lanes.bulk_waiting() || self.gate_open(&mut state, now);
                if let Some(frame) = state.lanes.pick(open) {
                    if open {
                        // The gate clock runs only while a bulk frame waits.
                        state.gate_since = None;
                    }
                    drop(state);
                    self.writable.notify_waiters();
                    return Some(frame);
                }
                if state.closed && state.lanes.is_empty() {
                    return None;
                }
                state.gate_since.map(|since| since + BULK_GATE_MAX_WAIT)
            };
            match (gate_deadline, &self.delivery) {
                (Some(deadline), Some(delivery)) => {
                    tokio::select! {
                        _ = self.readable.notified() => {}
                        _ = delivery.changed() => {}
                        _ = tokio::time::sleep_until(deadline) => {}
                    }
                }
                _ => self.readable.notified().await,
            }
        }
    }
}

/// The socket writer's end of a [`HostOutbox`]. Dropping it (the session's
/// transport ended) closes the queue and fails every waiting producer.
pub(crate) struct OutboxReader(pub(crate) Arc<HostOutbox>);

impl Outbox<Vec<u8>> for OutboxReader {
    fn next(&mut self) -> impl std::future::Future<Output = Option<Vec<u8>>> + Send {
        self.0.next_frame()
    }
}

impl Drop for OutboxReader {
    fn drop(&mut self) {
        self.0.close();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(id: u64, len: usize) -> Vec<u8> {
        let mut json = format!(r#"{{"id":{id},"ok":""#).into_bytes();
        json.resize(len.max(json.len() + 2), b'x');
        let end = json.len() - 2;
        json[end..].copy_from_slice(br#""}"#);
        json
    }

    fn id_of(frame: &[u8]) -> u64 {
        rpc_frame_id(frame).expect("id")
    }

    const BIG: usize = 64 * 1024;
    const SMALL: usize = 64;

    fn push(lanes: &mut Lanes, to: &str, frame: Vec<u8>) {
        let key = StreamKey::of_rpc(to, &frame);
        lanes.push_data(key, frame);
    }

    #[test]
    fn reads_rpc_frame_ids() {
        assert_eq!(rpc_frame_id(br#"{"id":42,"ok":1}"#), Some(42));
        assert_eq!(rpc_frame_id(br#"{"id":7}"#), Some(7));
        assert_eq!(rpc_frame_id(br#"{"ok":1,"id":3}"#), None);
        assert_eq!(rpc_frame_id(br#"{"id":"x"}"#), None);
        assert_eq!(rpc_frame_id(b""), None);
    }

    #[test]
    fn a_small_reply_passes_queued_bulk_of_other_streams() {
        let mut lanes = Lanes::default();
        for id in 1..=4 {
            push(&mut lanes, "a", frame(id, BIG));
        }
        push(&mut lanes, "b", frame(9, SMALL));
        let first = lanes.pick(true).unwrap();
        assert_eq!(id_of(&first), 9, "the small reply goes before queued bulk");
        let rest: Vec<u64> = std::iter::from_fn(|| lanes.pick(true))
            .map(|f| id_of(&f))
            .collect();
        assert_eq!(rest, vec![1, 2, 3, 4]);
    }

    #[test]
    fn control_goes_first() {
        let mut lanes = Lanes::default();
        push(&mut lanes, "a", frame(1, SMALL));
        push(&mut lanes, "a", frame(2, BIG));
        assert!(lanes.push_control(b"echo".to_vec()));
        assert_eq!(lanes.pick(true).unwrap(), b"echo");
    }

    #[test]
    fn frames_of_one_stream_never_pass_each_other() {
        // Stream 1 is a stream reply: a bulk item, then small items and done.
        // Stream 2 is a small reply. Only stream 2 may pass stream 1's bulk.
        let mut lanes = Lanes::default();
        push(&mut lanes, "a", frame(1, BIG));
        push(&mut lanes, "a", frame(1, SMALL));
        push(&mut lanes, "a", frame(1, SMALL + 1));
        push(&mut lanes, "a", frame(2, SMALL));
        push(&mut lanes, "b", frame(1, SMALL + 2));
        let out: Vec<(u64, usize)> = std::iter::from_fn(|| lanes.pick(true))
            .map(|f| (id_of(&f), f.len()))
            .collect();
        let stream_1_on_a: Vec<usize> = out
            .iter()
            .filter(|(id, len)| *id == 1 && *len != SMALL + 2)
            .map(|(_, len)| *len)
            .collect();
        assert_eq!(stream_1_on_a, vec![BIG, SMALL, SMALL + 1]);
        assert_eq!(out.len(), 5);
        // The other streams' small frames went ahead of the bulk one.
        assert_eq!(out[0].0, 2);
        assert_eq!(out[1], (1, SMALL + 2));
    }

    #[test]
    fn a_closing_frame_follows_every_frame_queued_for_its_connection() {
        let mut lanes = Lanes::default();
        push(&mut lanes, "a", frame(1, BIG));
        push(&mut lanes, "a", frame(2, SMALL));
        push(&mut lanes, "b", frame(3, SMALL));
        assert!(lanes.push_after_conn("a", b"closing a".to_vec()));
        assert!(lanes.push_after_conn("c", b"closing c".to_vec()));
        let out: Vec<Vec<u8>> = std::iter::from_fn(|| lanes.pick(true)).collect();
        let at = |needle: &[u8]| out.iter().position(|f| f == needle).unwrap();
        // Nothing waits for "c": its closing frame goes at once.
        assert_eq!(out[0], b"closing c");
        assert_eq!(*out.last().unwrap(), b"closing a".to_vec());
        assert!(at(b"closing a") > at(&frame(1, BIG)));
        assert_eq!(out.len(), 5);
    }

    #[test]
    fn bulk_streams_take_turns() {
        let mut lanes = Lanes::default();
        push(&mut lanes, "a", frame(1, BIG));
        push(&mut lanes, "a", frame(1, BIG + 1));
        push(&mut lanes, "b", frame(5, BIG));
        push(&mut lanes, "b", frame(5, BIG + 1));
        let out: Vec<u64> = std::iter::from_fn(|| lanes.pick(true))
            .map(|f| id_of(&f))
            .collect();
        assert_eq!(out, vec![1, 5, 1, 5]);
    }

    #[test]
    fn an_endless_interactive_flood_cannot_starve_bulk() {
        let mut lanes = Lanes::default();
        push(&mut lanes, "bulk", frame(1, BIG));
        let mut sent_interactive = 0usize;
        let mut id = 100;
        let bulk_after = loop {
            // Keep the interactive lane non-empty forever.
            push(&mut lanes, "chatty", frame(id, 1024));
            id += 1;
            let picked = lanes.pick(true).unwrap();
            if picked.len() == BIG {
                break sent_interactive;
            }
            sent_interactive += picked.len();
            assert!(
                sent_interactive <= INTERACTIVE_BURST + 1024,
                "bulk starved behind {sent_interactive} interactive bytes"
            );
        };
        assert!(bulk_after >= INTERACTIVE_BURST);
    }

    #[test]
    fn a_closed_gate_holds_bulk_but_not_interactive() {
        let mut lanes = Lanes::default();
        push(&mut lanes, "a", frame(1, BIG));
        assert!(lanes.pick(false).is_none());
        push(&mut lanes, "b", frame(2, SMALL));
        assert_eq!(id_of(&lanes.pick(false).unwrap()), 2);
        assert!(lanes.pick(false).is_none());
        assert_eq!(id_of(&lanes.pick(true).unwrap()), 1);
    }

    #[test]
    fn lanes_are_bounded_in_bytes() {
        let mut lanes = Lanes::default();
        let mut queued = 0;
        while lanes.has_room(BIG) {
            push(&mut lanes, "a", frame(queued as u64, BIG));
            queued += 1;
        }
        assert_eq!(queued, BULK_BUDGET / BIG);
        // A full bulk lane leaves the interactive lane open.
        assert!(lanes.has_room(SMALL));
        lanes.pick(true).unwrap();
        assert!(lanes.has_room(BIG));
    }

    #[tokio::test(start_paused = true)]
    async fn producers_wait_for_room_and_fail_once_closed() {
        let outbox = HostOutbox::new(None);
        let mut reader = OutboxReader(outbox.clone());
        for id in 0..(BULK_BUDGET / BIG) as u64 {
            outbox
                .data(StreamKey::new("a", Some(id)), frame(id, BIG))
                .await
                .unwrap();
        }
        let blocked = tokio::spawn({
            let outbox = outbox.clone();
            async move {
                outbox
                    .data(StreamKey::new("a", Some(99)), frame(99, BIG))
                    .await
            }
        });
        tokio::task::yield_now().await;
        assert!(
            !blocked.is_finished(),
            "a full lane must make the producer wait"
        );
        reader.next().await.unwrap();
        blocked.await.unwrap().unwrap();
        drop(reader);
        assert!(
            outbox
                .data(StreamKey::new("a", None), frame(1, SMALL))
                .await
                .is_err()
        );
        assert!(!outbox.control(b"x".to_vec()));
    }
}
