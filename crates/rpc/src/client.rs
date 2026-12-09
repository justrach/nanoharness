//! Client side: request/stream multiplexing over string frames + the WebSocket dialer.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use harness_sync::direct_control::{CALL, CHALLENGE, Challenge, Envelope, OFFER, Purpose};
use serde_json::{Value, json};
use tokio::sync::{mpsc, oneshot};

use crate::{ClientFrame, RpcError, ServerFrame, relay_first_action_method};

const DIRECT_CONTROL_CHALLENGE_TIMEOUT: Duration = Duration::from_secs(10);

/// The engine supplies its locally authenticated account and its own device's
/// signer. The RPC client checks the challenge against the connection's target
/// and that account before asking the signer to build a v1 envelope.
pub trait DirectControlSigner: Send + Sync {
    fn account_id(&self) -> Option<String>;
    fn sign(
        &self,
        challenge: Challenge,
        purpose: Purpose,
        method: &str,
        body: &[u8],
    ) -> Result<Envelope, RpcError>;
}

pub(crate) struct DirectControlPeer {
    pub host_id: String,
    pub signer: Arc<dyn DirectControlSigner>,
}

enum RpcRoute {
    Local,
    Relay(Option<DirectControlPeer>),
}

fn direct_control_wire_refusal(host_id: &str, wire_method: &str, err: RpcError) -> RpcError {
    let unsupported = match &err {
        RpcError::UnknownMethod(method) => method == wire_method,
        RpcError::Failed(text) => {
            text == &format!("method {wire_method} is not forwardable over DeviceRelay")
        }
        _ => false,
    };
    if unsupported {
        RpcError::Failed(format!(
            "Device {host_id} doesn't support verified direct controls. Update CodeGraff on that device."
        ))
    } else {
        err
    }
}

/// Per-stream queue depth seen by the consumer.
const STREAM_QUEUE_CAP: usize = 256;

/// Items a stream may hold beyond [`STREAM_QUEUE_CAP`] while its consumer is
/// behind. The connection reader never awaits one stream's consumer: it used
/// to, and one slow tab's watch (a busy terminal, a background transcript)
/// paused every other stream AND every unary reply behind it — the whole app
/// froze once enough tabs were open (user report: "more than 4 tabs open it
/// just dies"). A consumer this far behind is stuck, not slow: its stream is
/// cancelled and ends after the queued items drain, so watchers resubscribe
/// fresh instead of the connection stalling for everyone.
const STREAM_BACKLOG_CAP: usize = 1024;

enum Pending {
    Call(oneshot::Sender<Result<serde_json::Value, RpcError>>),
    Stream(Arc<StreamSink>),
    CheckedStream {
        items: Arc<StreamSink>,
        ready: Option<oneshot::Sender<Result<(), RpcError>>>,
    },
}

/// One stream's delivery side: the consumer's bounded queue plus an ordered
/// overflow drained by a per-stream pump task while the queue is full.
struct StreamSink {
    tx: mpsc::Sender<serde_json::Value>,
    backlog: Mutex<Backlog>,
}

#[derive(Default)]
struct Backlog {
    items: VecDeque<serde_json::Value>,
    pumping: bool,
}

enum Delivery {
    Delivered,
    /// The consumer dropped its receiver.
    Closed,
    /// The consumer is [`STREAM_BACKLOG_CAP`] items behind.
    Stuck,
}

impl StreamSink {
    fn new(tx: mpsc::Sender<serde_json::Value>) -> Arc<Self> {
        Arc::new(Self {
            tx,
            backlog: Mutex::new(Backlog::default()),
        })
    }

    /// Hand `item` to the consumer without ever waiting on it. Order is kept:
    /// once anything is backlogged, later items queue behind it.
    fn deliver(self: &Arc<Self>, item: serde_json::Value) -> Delivery {
        let mut backlog = self.backlog.lock().unwrap_or_else(PoisonError::into_inner);
        let item = if backlog.items.is_empty() {
            match self.tx.try_send(item) {
                Ok(()) => return Delivery::Delivered,
                Err(mpsc::error::TrySendError::Closed(_)) => return Delivery::Closed,
                Err(mpsc::error::TrySendError::Full(item)) => item,
            }
        } else if self.tx.is_closed() {
            return Delivery::Closed;
        } else if backlog.items.len() >= STREAM_BACKLOG_CAP {
            return Delivery::Stuck;
        } else {
            item
        };
        backlog.items.push_back(item);
        if !backlog.pumping {
            backlog.pumping = true;
            let sink = self.clone();
            tokio::spawn(async move { sink.pump().await });
        }
        Delivery::Delivered
    }

    async fn pump(self: Arc<Self>) {
        loop {
            let permit = self.tx.reserve().await;
            let mut backlog = self.backlog.lock().unwrap_or_else(PoisonError::into_inner);
            match (permit, backlog.items.pop_front()) {
                (Ok(permit), Some(item)) => permit.send(item),
                (Err(_), _) => {
                    backlog.items.clear();
                    backlog.pumping = false;
                    return;
                }
                (Ok(_), None) => {
                    backlog.pumping = false;
                    return;
                }
            }
        }
    }
}

struct Shared {
    pending: Mutex<HashMap<u64, Pending>>,
}

impl Shared {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<u64, Pending>> {
        self.pending.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// A multiplexing RPC client over any string-frame duplex ([`crate::memory_client`] or
/// [`connect_ws`]). Cheap to clone-by-Arc internally; use one per connection.
pub struct RpcClient {
    out: mpsc::Sender<String>,
    shared: Arc<Shared>,
    next_id: AtomicU64,
    reader: tokio::task::JoinHandle<()>,
    route: RpcRoute,
    /// Why the transport failed, when it did; set before the reader sees the
    /// inbound channel close.
    close_reason: Arc<std::sync::OnceLock<String>>,
}

/// Owned stream receiver whose drop immediately cancels the server task.
pub struct RpcSubscription {
    id: u64,
    items: Option<mpsc::Receiver<Value>>,
    out: mpsc::Sender<String>,
    shared: Arc<Shared>,
}

impl RpcSubscription {
    pub async fn recv(&mut self) -> Option<serde_json::Value> {
        self.items.as_mut()?.recv().await
    }

    fn into_receiver(mut self) -> mpsc::Receiver<Value> {
        // The legacy unscoped subscription API cancels on the next item
        // after its receiver is dropped, rather than in this wrapper's Drop.
        self.items.take().expect("subscription owns its receiver")
    }
}

impl Drop for RpcSubscription {
    fn drop(&mut self) {
        if self.items.is_none() || self.shared.lock().remove(&self.id).is_none() {
            return;
        }
        let Ok(frame) = serde_json::to_string(&ClientFrame {
            id: self.id,
            method: None,
            params: serde_json::Value::Null,
            cancel: true,
        }) else {
            return;
        };
        match self.out.try_send(frame) {
            Ok(()) | Err(mpsc::error::TrySendError::Closed(_)) => {}
            Err(mpsc::error::TrySendError::Full(frame)) => {
                let out = self.out.clone();
                if let Ok(runtime) = tokio::runtime::Handle::try_current() {
                    runtime.spawn(async move {
                        let _ = out.send(frame).await;
                    });
                }
            }
        }
    }
}

impl RpcClient {
    /// Wrap an existing duplex: `out` carries client frames, `inbound` server frames.
    pub fn new(out: mpsc::Sender<String>, inbound: mpsc::Receiver<String>) -> Self {
        Self::with_route(out, inbound, RpcRoute::Local)
    }

    pub(crate) fn new_relay(
        out: mpsc::Sender<String>,
        inbound: mpsc::Receiver<String>,
        peer: Option<DirectControlPeer>,
    ) -> Self {
        Self::with_route(out, inbound, RpcRoute::Relay(peer))
    }

    fn with_route(
        out: mpsc::Sender<String>,
        mut inbound: mpsc::Receiver<String>,
        route: RpcRoute,
    ) -> Self {
        let shared = Arc::new(Shared {
            pending: Mutex::new(HashMap::new()),
        });
        let reader_shared = shared.clone();
        let reader_out = out.clone();
        let reader = tokio::spawn(async move {
            while let Some(payload) = inbound.recv().await {
                for line in payload.lines() {
                    let line = line.trim();
                    if line.is_empty() {
                        continue;
                    }
                    let frame: ServerFrame = match serde_json::from_str(line) {
                        Ok(frame) => frame,
                        Err(err) => {
                            tracing::warn!(error = %err, "rpc: dropping malformed server frame");
                            continue;
                        }
                    };
                    route_frame(&reader_shared, &reader_out, frame).await;
                }
            }
            // Connection closed: fail everything still pending.
            let drained: Vec<Pending> = {
                let mut pending = reader_shared.lock();
                pending.drain().map(|(_, p)| p).collect()
            };
            for entry in drained {
                match entry {
                    Pending::Call(tx) => {
                        let _ = tx.send(Err(RpcError::Closed));
                    }
                    Pending::CheckedStream {
                        ready: Some(ready), ..
                    } => {
                        let _ = ready.send(Err(RpcError::Closed));
                    }
                    Pending::Stream(_) | Pending::CheckedStream { ready: None, .. } => {}
                }
                // Stream item receivers end by sender drop.
            }
        });
        Self {
            out,
            shared,
            next_id: AtomicU64::new(1),
            reader,
            route,
            close_reason: Arc::default(),
        }
    }

    /// Why the connection failed (an oversized frame, a reset socket), once
    /// calls on it fail with [`RpcError::Closed`]; `None` for a clean close
    /// or a live connection.
    pub fn close_reason(&self) -> Option<String> {
        self.close_reason.get().cloned()
    }

    fn direct_control_peer(&self) -> Result<&DirectControlPeer, RpcError> {
        match &self.route {
            RpcRoute::Relay(Some(peer)) => Ok(peer),
            _ => Err(RpcError::Failed(
                "Verified direct controls require a signed-in device.".into(),
            )),
        }
    }

    async fn direct_control_challenge(
        &self,
        peer: &DirectControlPeer,
        purpose: Purpose,
    ) -> Result<Challenge, RpcError> {
        let account = peer
            .signer
            .account_id()
            .filter(|id| !id.is_empty())
            .ok_or_else(|| RpcError::Failed("Sign in to use verified direct controls.".into()))?;
        let call = self.call_raw(CHALLENGE, json!({"purpose": purpose}));
        let response = tokio::time::timeout(DIRECT_CONTROL_CHALLENGE_TIMEOUT, call)
            .await
            .map_err(|_| RpcError::Transport("direct control challenge timed out".into()))?
            .map_err(|err| direct_control_wire_refusal(&peer.host_id, CHALLENGE, err))?;
        let challenge: Challenge = serde_json::from_value(response)
            .map_err(|_| RpcError::Failed("Invalid direct control challenge reply.".into()))?;
        let pairing_matches = match purpose {
            Purpose::Pair => !challenge.pairing_id.is_empty(),
            Purpose::Action => challenge.pairing_id.is_empty(),
        };
        if challenge.account_id != account
            || challenge.host_id != peer.host_id
            || challenge.nonce.is_empty()
            || !pairing_matches
            || peer.signer.account_id().as_deref() != Some(account.as_str())
        {
            return Err(RpcError::Failed(
                "Direct control challenge did not match this account, target or purpose.".into(),
            ));
        }
        Ok(challenge)
    }

    async fn prepare_outgoing<'a>(
        &self,
        method: &'a str,
        params: Value,
    ) -> Result<(&'a str, Value), RpcError> {
        if matches!(self.route, RpcRoute::Local) {
            return Ok((method, params));
        }
        if matches!(method, CHALLENGE | CALL | OFFER) {
            return Err(RpcError::Failed(
                "Use the device link's verified direct control flow.".into(),
            ));
        }
        if !relay_first_action_method(method) {
            return Ok((method, params));
        }
        let peer = self.direct_control_peer()?;
        let Value::Object(mut params) = params else {
            return Err(RpcError::BadParams(
                "direct control params must be an object".into(),
            ));
        };
        if let Some(target) = params.get("targetDeviceId") {
            let target = target
                .as_str()
                .ok_or_else(|| RpcError::BadParams("targetDeviceId must be a string".into()))?;
            if !target.is_empty() && target != peer.host_id {
                return Err(RpcError::BadParams(
                    "direct control target does not match device link".into(),
                ));
            }
        }
        // Local forwarding may have inserted a legacy label. It is not the
        // caller's identity and does not belong in the signed application body.
        params.remove("relayDeviceId");
        let body = serde_json::to_vec(&Value::Object(params))
            .map_err(|e| RpcError::BadParams(e.to_string()))?;
        let challenge = self.direct_control_challenge(peer, Purpose::Action).await?;
        let envelope = peer
            .signer
            .sign(challenge, Purpose::Action, method, &body)?;
        Ok((CALL, json!(envelope)))
    }

    pub(crate) async fn offer_control_pairing(&self) -> Result<String, RpcError> {
        let peer = self.direct_control_peer()?;
        let challenge = self.direct_control_challenge(peer, Purpose::Pair).await?;
        let envelope = peer.signer.sign(challenge, Purpose::Pair, OFFER, b"{}")?;
        let code = envelope.pairing_code();
        let response = self
            .call_raw(OFFER, json!(envelope))
            .await
            .map_err(|err| direct_control_wire_refusal(&peer.host_id, OFFER, err))?;
        if response.get("code").and_then(Value::as_str) != Some(code.as_str()) {
            return Err(RpcError::Failed(
                "Pairing codes did not match. Cancel pairing on the host and try again.".into(),
            ));
        }
        Ok(code)
    }

    /// Unary request. Device-room actions take a fresh challenge and use this
    /// same connection to send a single signed call, without automatic retry.
    pub async fn call(&self, method: &str, params: Value) -> Result<Value, RpcError> {
        let (method, params) = self.prepare_outgoing(method, params).await?;
        self.call_raw(method, params)
            .await
            .map_err(|err| self.outgoing_refusal(method, err))
    }

    fn outgoing_refusal(&self, method: &str, err: RpcError) -> RpcError {
        match (method, &self.route) {
            (CALL, RpcRoute::Relay(Some(peer))) => {
                direct_control_wire_refusal(&peer.host_id, method, err)
            }
            _ => err,
        }
    }

    async fn call_raw(&self, method: &str, params: Value) -> Result<Value, RpcError> {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = oneshot::channel();
        self.shared.lock().insert(id, Pending::Call(tx));
        // A caller that gives up (a deadline, a dropped future) takes its
        // entry with it: a link kept after a timed-out call must not hold
        // one entry per reply that never came.
        let _forget = ForgetCall {
            shared: &self.shared,
            id,
        };
        self.send(ClientFrame {
            id,
            method: Some(method.into()),
            params,
            cancel: false,
        })
        .await?;
        rx.await.map_err(|_| RpcError::Closed)?
    }

    /// Typed unary request.
    pub async fn call_as<T: serde::de::DeserializeOwned>(
        &self,
        method: &str,
        params: serde_json::Value,
    ) -> Result<T, RpcError> {
        let value = self.call(method, params).await?;
        serde_json::from_value(value).map_err(|e| RpcError::BadParams(e.to_string()))
    }

    /// Streaming request: items arrive on the receiver; it closes when the server sends
    /// `{done}` or `{err}`, or the connection drops. Dropping the receiver cancels the
    /// stream server-side only once the reader notices the dead channel — when the
    /// next item arrives, so a quiet stream lingers. Prefer [`Self::subscribe_scoped`]
    /// for streams a caller drops early (one-shot snapshots, deselected chats).
    pub async fn subscribe(
        &self,
        method: &str,
        params: serde_json::Value,
    ) -> Result<mpsc::Receiver<serde_json::Value>, RpcError> {
        let (method, params) = self.prepare_outgoing(method, params).await?;
        if self.is_signed_stream(method) {
            let subscription = self.start_checked_stream(method, params).await?;
            return Ok(subscription.into_receiver());
        }
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = mpsc::channel(STREAM_QUEUE_CAP);
        self.shared
            .lock()
            .insert(id, Pending::Stream(StreamSink::new(tx)));
        self.send(ClientFrame {
            id,
            method: Some(method.into()),
            params,
            cancel: false,
        })
        .await
        .inspect_err(|_| {
            self.shared.lock().remove(&id);
        })?;
        Ok(rx)
    }

    /// A stream whose drop cancels it server-side at once, without waiting for
    /// an acknowledgement or first item (so legitimately silent streams work).
    pub async fn subscribe_scoped(
        &self,
        method: &str,
        params: serde_json::Value,
    ) -> Result<RpcSubscription, RpcError> {
        let (method, params) = self.prepare_outgoing(method, params).await?;
        if self.is_signed_stream(method) {
            return self.start_checked_stream(method, params).await;
        }
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let (tx, rx) = mpsc::channel(STREAM_QUEUE_CAP);
        self.shared
            .lock()
            .insert(id, Pending::Stream(StreamSink::new(tx)));
        // Own the cancellation before sending, so dropping this future while
        // the outbound channel is backpressured still cancels the stream.
        let subscription = RpcSubscription {
            id,
            items: Some(rx),
            out: self.out.clone(),
            shared: self.shared.clone(),
        };
        self.send(ClientFrame {
            id,
            method: Some(method.into()),
            params,
            cancel: false,
        })
        .await?;
        Ok(subscription)
    }

    /// Streaming request with a server acknowledgement before returning.
    ///
    /// Use this for optional/versioned stream methods: an older server's
    /// `unknown method` is returned distinctly instead of looking like an empty stream.
    pub async fn subscribe_checked(
        &self,
        method: &str,
        params: serde_json::Value,
    ) -> Result<RpcSubscription, RpcError> {
        let (method, params) = self.prepare_outgoing(method, params).await?;
        self.start_checked_stream(method, params).await
    }

    fn is_signed_stream(&self, method: &str) -> bool {
        method == CALL && matches!(self.route, RpcRoute::Relay(Some(_)))
    }

    async fn start_checked_stream(
        &self,
        method: &str,
        params: Value,
    ) -> Result<RpcSubscription, RpcError> {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let (items_tx, items_rx) = mpsc::channel(STREAM_QUEUE_CAP);
        let (ready_tx, ready_rx) = oneshot::channel();
        self.shared.lock().insert(
            id,
            Pending::CheckedStream {
                items: StreamSink::new(items_tx),
                ready: Some(ready_tx),
            },
        );
        let subscription = RpcSubscription {
            id,
            items: Some(items_rx),
            out: self.out.clone(),
            shared: self.shared.clone(),
        };
        self.send(ClientFrame {
            id,
            method: Some(method.into()),
            params,
            cancel: false,
        })
        .await
        .inspect_err(|_| {
            self.shared.lock().remove(&id);
        })?;
        // A host may signal readiness with the first item instead of an ACK.
        // Waiting for quiet terminal output must not expire the subscription.
        ready_rx
            .await
            .map_err(|_| RpcError::Closed)?
            .map_err(|err| self.outgoing_refusal(method, err))?;
        Ok(subscription)
    }

    async fn send(&self, frame: ClientFrame) -> Result<(), RpcError> {
        let json = serde_json::to_string(&frame)
            .map_err(|e| RpcError::Transport(format!("serialize frame: {e}")))?;
        self.out.send(json).await.map_err(|_| RpcError::Closed)
    }
}

impl Drop for RpcClient {
    fn drop(&mut self) {
        self.reader.abort();
    }
}

/// Removes a unary call's pending entry when the call ends, however it ends
/// (a reply already removed it; then this is a no-op).
struct ForgetCall<'a> {
    shared: &'a Shared,
    id: u64,
}

impl Drop for ForgetCall<'_> {
    fn drop(&mut self) {
        self.shared.lock().remove(&self.id);
    }
}

async fn route_frame(shared: &Arc<Shared>, out: &mpsc::Sender<String>, frame: ServerFrame) {
    let id = frame.id;
    if let Some(err) = frame.err {
        let error = wire_error(err);
        match shared.lock().remove(&id) {
            Some(Pending::Call(tx)) => {
                let _ = tx.send(Err(error));
            }
            Some(Pending::CheckedStream {
                ready: Some(ready), ..
            }) => {
                let _ = ready.send(Err(error));
            }
            Some(Pending::Stream(_)) | Some(Pending::CheckedStream { ready: None, .. }) | None => {
                // Stream errored: the sender drop closes the receiver.
                tracing::debug!(id, %error, "rpc: stream ended with error");
            }
        }
        return;
    }
    if let Some(value) = frame.ok {
        let mut pending = shared.lock();
        if matches!(pending.get(&id), Some(Pending::Call(_))) {
            if let Some(Pending::Call(tx)) = pending.remove(&id) {
                let _ = tx.send(Ok(value));
            }
        } else if let Some(Pending::CheckedStream { ready, .. }) = pending.get_mut(&id)
            && let Some(ready) = ready.take()
        {
            let _ = ready.send(Ok(()));
        }
        return;
    }
    if let Some(item) = frame.item {
        let ready = match shared.lock().get_mut(&id) {
            Some(Pending::CheckedStream { ready, .. }) => ready.take(),
            _ => None,
        };
        if let Some(ready) = ready {
            let _ = ready.send(Ok(()));
        }
        let sink = match shared.lock().get(&id) {
            Some(Pending::Stream(sink)) => Some(sink.clone()),
            Some(Pending::CheckedStream { items, .. }) => Some(items.clone()),
            _ => None,
        };
        let dead = match sink.map(|sink| sink.deliver(item)) {
            Some(Delivery::Delivered) | None => false,
            Some(Delivery::Closed) => true,
            Some(Delivery::Stuck) => {
                tracing::warn!(id, "rpc: stream consumer stuck; cancelling its stream");
                true
            }
        };
        if dead {
            // Receiver dropped or stuck — cancel server-side and forget the
            // stream. A stuck consumer still drains its backlog, then ends.
            shared.lock().remove(&id);
            if let Ok(json) = serde_json::to_string(&ClientFrame {
                id,
                method: None,
                params: serde_json::Value::Null,
                cancel: true,
            }) {
                let _ = out.send(json).await;
            }
        }
        return;
    }
    if frame.done
        && let Some(Pending::CheckedStream {
            ready: Some(ready), ..
        }) = shared.lock().remove(&id)
    {
        let _ = ready.send(Ok(()));
    }
}

fn wire_error(error: String) -> RpcError {
    error
        .strip_prefix("unknown method: ")
        .map(|method| RpcError::UnknownMethod(method.to_owned()))
        .unwrap_or(RpcError::Failed(error))
}

/// How long a dial may take before we give up.
///
/// This is localhost: a real engine answers in milliseconds. Without a bound,
/// *any* other process holding the port accepts the TCP connection and then
/// never completes the WebSocket handshake, and the caller waits forever — a
/// stranger on port 27654 would hang the app at boot rather than degrade it.
const CONNECT_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(5);

/// Dial a WebSocket RPC server (`ws://127.0.0.1:{ipc_port}`).
pub async fn connect_ws(url: &str) -> Result<RpcClient, RpcError> {
    connect_ws_with_bearer(url, None).await
}

/// Dial a WebSocket RPC server with an optional `Authorization: Bearer` header.
pub async fn connect_ws_with_bearer(
    url: &str,
    bearer: Option<&str>,
) -> Result<RpcClient, RpcError> {
    use tokio_tungstenite::tungstenite::client::IntoClientRequest;

    let mut request = url
        .into_client_request()
        .map_err(|e| RpcError::Transport(e.to_string()))?;
    if let Some(token) = bearer.map(str::trim).filter(|token| !token.is_empty()) {
        let header = format!("Bearer {token}").parse().map_err(
            |e: tokio_tungstenite::tungstenite::http::header::InvalidHeaderValue| {
                RpcError::Transport(e.to_string())
            },
        )?;
        request.headers_mut().insert("authorization", header);
    }
    let (ws, _) = tokio::time::timeout(
        CONNECT_TIMEOUT,
        tokio_tungstenite::connect_async_with_config(request, Some(crate::ws::config()), false),
    )
    .await
    .map_err(|_| RpcError::Transport(format!("timed out dialing {url}")))?
    .map_err(|e| RpcError::Transport(e.to_string()))?;
    let (out_tx, out_rx) = mpsc::channel::<String>(256);
    let (in_tx, in_rx) = mpsc::channel::<String>(256);
    let client = RpcClient::new(out_tx, in_rx);
    let close_reason = client.close_reason.clone();
    let url = url.to_owned();
    tokio::spawn(async move {
        // Hold `in_tx` until the reason is recorded, so a caller woken by
        // `RpcError::Closed` already sees it.
        if let Some(reason) = crate::ws::pump(ws, out_rx, in_tx.clone()).await {
            tracing::warn!(%reason, %url, "rpc: lost the connection");
            let _ = close_reason.set(reason);
        }
        drop(in_tx);
    });
    Ok(client)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{DeviceKeypair, methods};
    use base64::{Engine as _, engine::general_purpose::STANDARD};

    const ACCOUNT: &str = "synthetic-account";
    const HOST: &str = "synthetic-host";
    const DEVICE: &str = "synthetic-desktop";

    struct SyntheticSigner {
        account: Mutex<Option<String>>,
        key: DeviceKeypair,
    }

    impl SyntheticSigner {
        fn new() -> Arc<Self> {
            Arc::new(Self {
                account: Mutex::new(Some(ACCOUNT.into())),
                key: DeviceKeypair::from_bytes([9; 32], [7; 32]),
            })
        }
    }

    impl DirectControlSigner for SyntheticSigner {
        fn account_id(&self) -> Option<String> {
            self.account.lock().unwrap().clone()
        }

        fn sign(
            &self,
            challenge: Challenge,
            purpose: Purpose,
            method: &str,
            body: &[u8],
        ) -> Result<Envelope, RpcError> {
            let mut envelope = Envelope {
                account_id: challenge.account_id,
                host_id: challenge.host_id,
                pairing_id: challenge.pairing_id,
                nonce: challenge.nonce,
                device_id: DEVICE.into(),
                public_key: STANDARD.encode(self.key.verifying_key()),
                operation_id: uuid::Uuid::new_v4().to_string(),
                method: method.into(),
                body: STANDARD.encode(body),
                signature: String::new(),
            };
            envelope.signature =
                STANDARD.encode(self.key.sign(&envelope.signing_bytes(purpose, body)));
            Ok(envelope)
        }
    }

    struct Endpoint {
        sent: mpsc::Receiver<String>,
        reply: mpsc::Sender<String>,
    }

    fn test_link(route: RpcRoute) -> (RpcClient, Endpoint) {
        let (out, sent) = mpsc::channel(8);
        let (reply, inbound) = mpsc::channel(8);
        (
            RpcClient::with_route(out, inbound, route),
            Endpoint { sent, reply },
        )
    }

    fn signed_link(signer: Arc<SyntheticSigner>) -> (RpcClient, Endpoint) {
        test_link(RpcRoute::Relay(Some(DirectControlPeer {
            host_id: HOST.into(),
            signer,
        })))
    }

    impl Endpoint {
        async fn next(&mut self) -> ClientFrame {
            let sent = self.sent.recv().await.expect("outgoing frame");
            serde_json::from_str(&sent).unwrap()
        }

        async fn send(&self, frame: ServerFrame) {
            self.reply
                .send(serde_json::to_string(&frame).unwrap())
                .await
                .unwrap();
        }

        async fn answer(&self, id: u64, ok: Value) {
            self.send(ServerFrame {
                id,
                ok: Some(ok),
                ..Default::default()
            })
            .await;
        }

        async fn challenge(&mut self, purpose: Purpose, nonce: &str) {
            let frame = self.next().await;
            assert_eq!(frame.method.as_deref(), Some(CHALLENGE));
            assert_eq!(frame.params, json!({"purpose": purpose}));
            self.answer(
                frame.id,
                json!({
                    "accountId": ACCOUNT, "hostId": HOST, "nonce": nonce,
                    "pairingId": if purpose == Purpose::Pair { "invitation" } else { "" },
                }),
            )
            .await;
        }

        async fn envelope(
            &mut self,
            outer: &str,
            purpose: Purpose,
            inner: &str,
            nonce: &str,
        ) -> (u64, Envelope) {
            let frame = self.next().await;
            assert_eq!(frame.method.as_deref(), Some(outer));
            let envelope: Envelope = serde_json::from_value(frame.params).unwrap();
            assert_eq!(envelope.account_id, ACCOUNT);
            assert_eq!(envelope.host_id, HOST);
            assert_eq!(envelope.device_id, DEVICE);
            assert_eq!(envelope.method, inner);
            assert_eq!(envelope.nonce, nonce);
            assert_eq!(
                envelope.pairing_id,
                if purpose == Purpose::Pair {
                    "invitation"
                } else {
                    ""
                }
            );
            assert!(envelope.verifies(purpose, &envelope.body_bytes().unwrap()));
            (frame.id, envelope)
        }
    }

    #[tokio::test(start_paused = true)]
    async fn direct_control_action_uses_one_link_and_never_reissues_an_unacknowledged_call() {
        let signer = SyntheticSigner::new();
        let (client, mut host) = signed_link(signer.clone());
        let inputs = json!({"fileName":"synthetic e\u{0301} ✨.png", "targetDeviceId":HOST});
        let stamped = crate::stamp_relay_caller(inputs.clone(), "legacy-label");
        assert!(stamped.get("relayDeviceId").is_some());
        let call = client.call(methods::UPLOAD_COMMIT, stamped);
        let observe = async {
            host.challenge(Purpose::Action, "nonce-action").await;
            let (_, proof) = host
                .envelope(
                    CALL,
                    Purpose::Action,
                    methods::UPLOAD_COMMIT,
                    "nonce-action",
                )
                .await;
            assert_eq!(
                proof.public_key,
                STANDARD.encode(signer.key.verifying_key())
            );
            assert_eq!(
                proof.body_bytes().unwrap(),
                serde_json::to_vec(&inputs).unwrap()
            );
            // The wire closed after the one signed request and before an ACK.
            drop(host.reply);
            host.sent
        };
        let (result, mut sent) =
            tokio::join!(tokio::time::timeout(Duration::from_secs(20), call), observe);
        assert!(matches!(result, Ok(Err(RpcError::Closed))));
        assert!(matches!(
            sent.try_recv(),
            Err(mpsc::error::TryRecvError::Empty)
        ));
    }

    #[tokio::test(start_paused = true)]
    async fn direct_control_rejects_wrong_scope_and_legacy_peer_before_signing() {
        for (account, target, nonce, pairing) in [
            ("another-account", HOST, "nonce", ""),
            (ACCOUNT, "different-host", "nonce", ""),
            (ACCOUNT, HOST, "", ""),
            (ACCOUNT, HOST, "nonce", "not-an-action-nonce"),
        ] {
            let (client, mut host) = signed_link(SyntheticSigner::new());
            let call = client.call(methods::SWITCH_REF, json!({"refName":"synthetic-ref"}));
            let observe =
                async {
                    let frame = host.next().await;
                    assert_eq!(frame.method.as_deref(), Some(CHALLENGE));
                    host.answer(frame.id, json!({
                    "accountId":account, "hostId":target, "nonce":nonce, "pairingId":pairing,
                })).await;
                };
            let (result, ()) =
                tokio::join!(tokio::time::timeout(Duration::from_secs(20), call), observe);
            assert!(
                matches!(result, Ok(Err(RpcError::Failed(text))) if text.contains("did not match"))
            );
            assert!(matches!(
                host.sent.try_recv(),
                Err(mpsc::error::TryRecvError::Empty)
            ));
        }

        let (client, mut host) = signed_link(SyntheticSigner::new());
        for target in [json!("other"), Value::Null] {
            let mismatching_target = client
                .call(methods::SWITCH_REF, json!({"targetDeviceId":target}))
                .await;
            assert!(matches!(mismatching_target, Err(RpcError::BadParams(_))));
            assert!(matches!(
                host.sent.try_recv(),
                Err(mpsc::error::TryRecvError::Empty)
            ));
        }
        let call = client.call(methods::SWITCH_REF, json!({"refName":"synthetic-ref"}));
        let observe = async {
            let frame = host.next().await;
            assert_eq!(frame.method.as_deref(), Some(CHALLENGE));
            host.send(ServerFrame {
                id: frame.id,
                err: Some(format!(
                    "method {CHALLENGE} is not forwardable over DeviceRelay"
                )),
                ..Default::default()
            })
            .await;
        };
        let (result, ()) =
            tokio::join!(tokio::time::timeout(Duration::from_secs(20), call), observe);
        assert!(
            matches!(result, Ok(Err(RpcError::Failed(text))) if text.contains("Update CodeGraff"))
        );
        assert!(matches!(
            host.sent.try_recv(),
            Err(mpsc::error::TryRecvError::Empty)
        ));
    }

    #[tokio::test(start_paused = true)]
    async fn direct_control_terminal_subscription_keeps_refusals_and_stream_items() {
        let (client, mut host) = signed_link(SyntheticSigner::new());
        let inputs = json!({"terminalId":"synthetic-terminal"});
        let mut previous_id = None;
        for (nonce, refusal) in [
            ("first", Some("Direct control pairing required.")),
            ("second", None),
        ] {
            let subscribe = client.subscribe_scoped(methods::SUBSCRIBE_TERMINAL, inputs.clone());
            let observe = async {
                host.challenge(Purpose::Action, nonce).await;
                let (id, proof) = host
                    .envelope(CALL, Purpose::Action, methods::SUBSCRIBE_TERMINAL, nonce)
                    .await;
                assert_eq!(
                    serde_json::from_slice::<Value>(&proof.body_bytes().unwrap()).unwrap(),
                    inputs
                );
                assert_ne!(previous_id.as_ref(), Some(&proof.operation_id));
                previous_id = Some(proof.operation_id);
                if let Some(refusal) = refusal {
                    host.send(ServerFrame {
                        id,
                        err: Some(refusal.into()),
                        ..Default::default()
                    })
                    .await;
                } else {
                    host.answer(id, json!({"stream":true})).await;
                }
                id
            };
            let (result, id) = tokio::join!(subscribe, observe);
            if let Some(refusal) = refusal {
                assert!(matches!(result, Err(RpcError::Failed(text)) if text == refusal));
            } else {
                let mut stream = result.unwrap();
                let item = json!({"syntheticOutput":true});
                host.send(ServerFrame {
                    id,
                    item: Some(item.clone()),
                    ..Default::default()
                })
                .await;
                assert_eq!(stream.recv().await, Some(item));
                drop(stream);
                let cancel = host.next().await;
                assert_eq!(cancel.id, id);
                assert!(cancel.cancel);
            }
        }
    }

    #[tokio::test(start_paused = true)]
    async fn direct_control_quiet_terminal_stream_does_not_need_a_readiness_ack() {
        let (client, mut host) = signed_link(SyntheticSigner::new());
        let subscribe = client.subscribe_scoped(methods::SUBSCRIBE_TERMINAL, json!({}));
        let item = json!({"syntheticOutput":true});
        let observe = async {
            host.challenge(Purpose::Action, "quiet").await;
            let (id, _) = host
                .envelope(CALL, Purpose::Action, methods::SUBSCRIBE_TERMINAL, "quiet")
                .await;
            tokio::time::sleep(Duration::from_secs(15)).await;
            host.send(ServerFrame {
                id,
                item: Some(item.clone()),
                ..Default::default()
            })
            .await;
        };
        let (result, ()) = tokio::join!(
            tokio::time::timeout(Duration::from_secs(20), subscribe),
            observe
        );
        assert_eq!(result.unwrap().unwrap().recv().await, Some(item));
    }

    #[tokio::test(start_paused = true)]
    async fn direct_control_pairing_checks_the_local_code_before_returning_it() {
        let (client, mut host) = signed_link(SyntheticSigner::new());
        for (nonce, same_code) in [("offer-a", true), ("offer-b", false)] {
            let offer = client.offer_control_pairing();
            let observe = async {
                host.challenge(Purpose::Pair, nonce).await;
                let (id, proof) = host.envelope(OFFER, Purpose::Pair, OFFER, nonce).await;
                assert_eq!(proof.body_bytes().unwrap(), b"{}");
                let expected = proof.pairing_code();
                let reply = if same_code {
                    expected.as_str()
                } else {
                    "mismatching-code"
                };
                host.answer(id, json!({"code": reply})).await;
                expected
            };
            let (result, expected) = tokio::join!(
                tokio::time::timeout(Duration::from_secs(20), offer),
                observe
            );
            if same_code {
                assert_eq!(result.unwrap().unwrap(), expected);
            } else {
                assert!(
                    matches!(result, Ok(Err(RpcError::Failed(text))) if text.contains("did not match"))
                );
            }
        }
    }

    #[tokio::test(start_paused = true)]
    async fn direct_control_refuses_unsigned_actions_without_changing_probes_or_local_ipc() {
        let (relay, mut host) = test_link(RpcRoute::Relay(None));
        let refused = relay
            .call(methods::QUEUE_COMMAND, json!({"relayDeviceId":"label"}))
            .await;
        assert!(
            matches!(refused, Err(RpcError::Failed(text)) if text.contains("signed-in device"))
        );
        assert!(matches!(
            host.sent.try_recv(),
            Err(mpsc::error::TryRecvError::Empty)
        ));
        for (client, mut peer, method) in [(relay, host, methods::GET_REMOTE_CONTROL), {
            let (client, peer) = test_link(RpcRoute::Local);
            (client, peer, methods::QUEUE_COMMAND)
        }] {
            let inputs = json!({"relayDeviceId":"label"});
            let call = client.call(method, inputs.clone());
            let observe = async {
                let frame = peer.next().await;
                assert_eq!(frame.method.as_deref(), Some(method));
                assert_eq!(frame.params, inputs);
                peer.answer(frame.id, json!({"accepted":true})).await;
            };
            let (result, ()) =
                tokio::join!(tokio::time::timeout(Duration::from_secs(20), call), observe);
            assert_eq!(result.unwrap().unwrap(), json!({"accepted":true}));
        }
    }

    #[tokio::test(start_paused = true)]
    async fn an_abandoned_call_leaves_no_pending_entry() {
        let (out, mut sent) = mpsc::channel(8);
        let (_inbound, inbound_rx) = mpsc::channel(8);
        let client = RpcClient::new(out, inbound_rx);
        let call = client.call("Never", serde_json::json!({}));
        let result = tokio::time::timeout(std::time::Duration::from_secs(1), call).await;
        assert!(result.is_err(), "nothing answers");
        assert!(sent.recv().await.is_some(), "the request went out");
        assert!(
            client.shared.lock().is_empty(),
            "the timed-out call left its entry"
        );
    }
}
