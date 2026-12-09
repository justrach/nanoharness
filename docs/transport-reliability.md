# Transport reliability: measured Cloudflare results

## What changed

High round-trip latency exposed unnecessary retransmission: every new edit sent
all previously unacknowledged chat batches again. The actor now tracks batches
in flight **per WebSocket session**. New edits send only new batches; reconnects
still replay the durable SQLite outbox with the same deduplication IDs. Explicit
quota retries retain their existing head-of-queue policy.

The shared Rust socket pump drives reads and writes independently. Its watchdogs
measure **byte inactivity**, including incomplete incoming WebSocket frames,
instead of imposing an absolute duration on an otherwise progressing transfer.
A full consumer queue remains bounded. Closing the consumer cancels both halves.

Messages larger than 16 KiB use 4 KiB WebSocket fragments with empty control pings
between fragments. Cloudflare answers those pings before the application message
is complete. This matters when the whole message fits in the local TCP buffer:
local writes can finish immediately while the remote uplink takes over a minute.
The application still receives one ordered message, with identical bytes. Small
messages and idle heartbeat cadence are unchanged. Large-message fragmentation
adds about 0.4% framing/control traffic; it is not a compression feature.

The document heartbeat remains 15 seconds with a 45-second inactivity lease;
relay transport retains its 10-second heartbeat and 25-second lease. The dialer
bounds DNS, TCP racing, TLS and upgrade together to 20 seconds. An interrupted
send closes the session because resuming a partial frame is unsafe. Documents
recover with their batch IDs and cursors; uncertain RPC mutations are not replayed.

## Live comparison against main

On 2026-09-15, the production Rust `ChatClient`, Loro document, SQLite outbox and
actual Cloudflare Worker/SQLite Durable Object handled synthetic test rooms.
The worker used unchanged edge source from **main `67c960f4`**, isolated bindings,
dev authentication and no production routes. Worker version:
`c2c7587e-b5f7-49ae-aefe-d9b54fc95039`.

A local proxy established verified TLS to Cloudflare and limited aggregate traffic
across both clients to **2,048 bytes/second per direction**, with **600 ms added
one-way delay**. Each run queued 20 edits at 100 ms intervals: 4,900 application
text bytes / 6,756 Loro update bytes. Every run used a fresh room and proxy.
Main and fixed versions ran alternately, three times each.

| Metric | Main, median (range) | Fixed, median (range) |
|---|---:|---:|
| Successful push attempts for 20 unique batches | 30 (30–61) | 20 (20–20) |
| Outbound HTTP/WebSocket bytes | 12,648 (12,648–24,338) | 8,912 (8,912–8,912) |
| Inbound HTTP/WebSocket bytes | 16,373 (15,542–16,397) | 11,922 (11,920–13,526) |
| Completion including final stats verification | 9.84 s (9.29–13.87) | 7.28 s (7.25–7.62) |
| Delivered rows / pending batches | 20 / 0, every run | 20 / 0, every run |
| Sender and receiver disconnects | 0, every run | 0, every run |

Median outbound bytes fell **29.5%**, inbound bytes **27.2%**, and completion time
**26.0%**. An earlier single comparison showed larger gains; the table deliberately
uses the repeated experiment. Three runs establish this workload's behavior,
not a fleet-wide performance distribution. These are decrypted HTTP/WebSocket
counts, **not physical network bytes**; TLS/TCP/IP overhead is excluded.

## Additional live fault and slow-link results

| Profile | Actual result |
|---|---|
| 1 KiB/s each direction, 1.2 s added one-way delay | 20/20 rows, 20 pushes, pending=0, no disconnects; completion 19.14 s |
| 30-second blackout, active connections reset, then 2 KiB/s + 600 ms restored | 20/20 rows, pending=0, 20 pushes; completion 41.19 s including outage |
| Every WebSocket upgrade rejected; first successful HTTP POST response discarded | 20/20 unique rows, 21 pushes, pending=0; completion 48.66 s; 18 upgrades blocked, 1 ACK lost |
| 128 KiB fresh-reader catchup, 2 KiB/s + 600 ms, WebSocket only | Main fails with `chat2 handshake failed`; fixed completes in 70.22 s, cursor=1, zero disconnects |
| 128 KiB upload and delivery to a second client, 2 KiB/s + 600 ms, WebSocket only | Exact document equality, pending=0, both clients stay connected; 139.80 s including setup |

The catchup update is 131,167 bytes, seeded directly before starting the impaired
reader. The upload sends that update through the impaired uplink. Neither large
transfer uses HTTP fallback. The HTTP fault is injected **after Cloudflare returns
success**, proving accepted-but-unacknowledged replay against actual server dedupe.
The live test uses persistent SQLite storage but does not restart the process;
a separate regression reopens the SQLite outbox before replay.

[Raw run outputs and metadata](transport-results/2026-09-15/) are committed beside
this report. The proxy forces HTTP connection close, so its connection counter
is not a production connection-pooling benchmark. Arrival-percentile recording
was refined during testing; p95 fields in raw output are not used for comparisons.

## Regression evidence

**85 Rust tests pass; 3 pre-existing live-edge tests remain ignored.** The live
matrix above is a separate executable. Clippy completes with existing warnings
in document/sync code. The isolated worker configuration also passes Wrangler's
deployment dry run.

- A locally buffered 132,000-byte UTF-8 message traverses a remote 2 KiB/s
  bottleneck; control pongs arrive before message completion, and reassembly
  preserves characters crossing fragment boundaries.
- A 128 KiB frame downloading at 2 KiB/s fails the original pump at 45 seconds;
  the new pump completes at 65 seconds under the same virtual byte transport.
- Healthy idle traffic over 601 virtual seconds remains **400 outbound / 240
  inbound WebSocket bytes**, one connection, in both versions. No extra idle
  traffic was introduced.
- Twenty edits with every acknowledgment withheld produce exactly 20 pushes.
- Blocked writes do not suppress inbound ACKs or cancellation. Inbound queue
  stalls close the session. Incoming pongs cannot keep a blocked writer alive;
  locally buffered unanswered echo/ping traffic cannot keep a dead peer alive.
- An accepted TCP socket that never answers its upgrade times out within 20 s.
- Existing tests cover lost-ACK replay, cursor repair, quota retry, persistence,
  relay supersede, credential rotation and zombie-host recovery.

The original negative controls are reproducible at `94cc6753`. Comparative byte
and idle tests also carry the original pump as a control. The initial PR's
absolute write timeout was insufficient: the slow-transfer tests exposed that
regression, and the final implementation uses byte progress and fragmentation.

## Reproduce

```sh
cargo test -p harness-sync -p harness-rpc --features harness-sync/mock-server
cargo test -p harness-sync --lib socket:: -- --nocapture
cargo clippy -p harness-sync -p harness-rpc --all-targets --features harness-sync/mock-server
cargo build -p harness-sync --example transport_live

# Requires authenticated Wrangler and an account with Workers/R2 enabled.
cd edge
npm ci
node_modules/.bin/wrangler r2 bucket create harness-transport-385-20260915
node_modules/.bin/wrangler deploy --config wrangler.transport-test.jsonc
cd ..

# Use the isolated workers.dev URL printed by deployment.
python3 scripts/run-transport-matrix.py \
  --binary target/debug/examples/transport_live \
  --origin https://zeron-transport-385-20260915.YOUR-SUBDOMAIN.workers.dev \
  --profile stream --output /tmp/transport-stream.json
# Repeat with: very-slow, outage, http, catchup, upload.
```

For the baseline, create a detached worktree at `67c960f4`, copy only
`crates/sync/examples/transport_live.rs` into its examples directory, and build
that same example there. Run the same proxy and streaming/catchup profiles with
its binary. The matrix driver owns and stops each proxy. Large transfers allow
up to 360 seconds for completion; the driver has a 420-second process limit.

After testing, delete only the isolated resources:

```sh
cd edge
node_modules/.bin/wrangler delete --config wrangler.transport-test.jsonc
node_modules/.bin/wrangler r2 bucket delete harness-transport-385-20260915
```

## Loopback relay bench

Device-relay changes are measured against a loopback fake of the `DeviceRoom`
relay before they are tried on a real network. `crates/rpc/tests/support/mod.rs`
holds the fake (the relay semantics the `device_room` integration tests use) and
a byte shaper in front of every socket. Each link is keyed `host` or by its
client `connId`; per direction it can add a delay, cap the byte rate, stall for
a time, or drop the connection at byte N, and `non_reading_client` joins a
client that never reads its socket. The shaper meters WebSocket bytes (the
upgrade included, no TLS) and the relay counts WebSocket messages per link.

`crates/rpc/tests/relay_bench.rs` runs one host and three client links through
it and prints three tables: small-call round trip while 2 MiB of replies cross
the same host relay (as one reply to another client, as four 512 KiB replies
queued at once, as 64 replies of 32 KiB, and as one reply to a client that
never reads), bytes on
the wire per small call on the caller's and the host's link, and frames per
idle minute per link. The host link carries +20 ms each way and a 1 MiB/s
uplink; client links +10 ms each way. Round trips use the real clock (the
shaper's delays dominate, so runs agree within a few milliseconds); the idle
minute uses paused tokio time. Nothing leaves 127.0.0.1 and no account is used.

```sh
cargo test -p harness-rpc --test relay_bench -- --ignored --nocapture
```

The same file's `compression_estimate` (also ignored) prints what deflate and
lz4 would save on synthetic replies and pushes; see "Compression" below.

The bench is ignored by default and asserts only that the links survive. Add a
scenario to it before changing relay framing, scheduling or liveness, and quote
its before and after tables in the pull request.

## Relay scheduling on the host uplink

Every client's replies leave a host on its one relay socket. Until batch two
they waited in one FIFO of 256 frames, so a small reply waited for every bulk
reply queued ahead of it, for any client. `crates/rpc/src/relay_outbox.rs` now
holds them in lanes: control frames (echo replies, nudge acknowledgements,
relay errors) first, then interactive frames (16 KiB or less, which the socket
sends whole), then bulk frames, one logical stream after another. A logical
stream is one RPC id to one client connection; its frames never pass each
other. After 256 KiB of interactive frames sent while a bulk frame was ready,
the bulk frame goes next, so bulk is never starved. Lanes are bounded in bytes
(4 MiB bulk, 1 MiB interactive); producers wait, control frames never do.
The one control frame that closes a connection (`peer_unavailable`, sent
when a client's requests outrun its dispatcher) waits for every reply the
host already produced for that connection: the client closes its link on it,
so a reply it overtook would be lost and a caller could retry a call that
already ran.

The socket's fragment pings now carry an 8-byte sequence number, and the
peer's pong (RFC 6455 requires it to echo the payload; the edge runtime and
tungstenite do) tells the host how many fragment bytes have crossed the
uplink (`harness_sync::socket::Delivery`). A bulk frame starts only when at
most 64 KiB of earlier bulk bytes are unanswered, so queued bulk stays on the
host, where a small reply can pass it, instead of filling the uplink's buffer,
where it cannot. The gate only waits on feedback that is coming: once the
oldest unanswered numbered ping is 10 s old (a peer that never answers, or
one that stopped answering while the socket still works), there is no gate;
and no frame waits on it for more than 2 s. Nothing in a device frame
changed.

| Small-call round trip, max of 20 (bench) | main | lanes |
|---|---:|---:|
| 2 MiB as one reply, in flight | 2009 ms | 2010 ms |
| 2 MiB as four 512 KiB replies, queued | 2014 ms | 511 ms |
| 2 MiB as 64 replies of 32 KiB, queued | 1989 ms | 115 ms |

What is left is the message in progress: a WebSocket message cannot be
interleaved with another, so a small reply still waits for the one bulk
message already on the wire (about a 512 KiB image chunk's 0.5 s here, all of
a 2 MiB reply's 2 s). The 32 KiB row shows what bounded pieces give, and is
what the wire change below is for.

### Splitting large replies: wire design (not built)

Only a change both ends understand can split one reply into pieces, and the
device frame codec has three implementations (Rust host and client in
`crates/rpc`, the edge relay in `edge/src/device-room.ts`, the iOS client in
`apps/ios/Harness/Sync/DeviceRelayClient.swift`). The design keeps every old
peer working:

- **Frame shape.** A piece is a device frame with kind `k: "rpc~"` and stream
  id `s: "<message number>"`, both of which the relay already forwards
  untouched (it rewrites only `to`/`from` and drops other header keys, so the
  signal cannot live in a new header field). The payload is one flag byte
  (bit 0: last piece) followed by up to 32 KiB of the ndjson line. The
  receiver appends pieces per `s` and, on the last, handles the whole line
  exactly as one `rpc` frame. Pieces of one message arrive in order (one
  socket, one relay hop); pieces of different messages interleave, and the
  host's lanes schedule them as one bulk stream each.
- **Negotiation.** A client that can reassemble sends `{"caps":["rpc~"]}` as
  the payload of its first `echo` frame. Hosts already echo the payload back
  unchanged, so an old host ignores it; a new host records the capability per
  `connId` and splits only replies over 64 KiB, only to connections that
  advertised it. An old client never advertises and never receives a piece.
  The relay needs no change.
- **Limits.** A receiver drops a message whose pieces exceed its reply cap
  (the same cap a whole frame has today) or whose `s` is reused before its
  last piece, and closes the link on a piece for a message it already
  finished. Pieces also keep each relayed WebSocket message far below the
  edge runtime's per-message limit that `MAX_PUSH_BYTES` in
  `crates/sync/src/chat_client.rs` documents.
- **Vectors.** Device frames have no shared vector file yet. Add
  `protocol/device-frame-vectors.json` with: the existing codec cases
  (`device-frame.test.ts` and the Rust codec tests port to it); encode cases
  for a first, middle and last piece; a reassembly case of two messages whose
  pieces interleave; a lone last piece; a piece after its message finished
  (reject); a message over the cap (drop); and the caps echo payload.
- **Runners.** Rust (`crates/rpc`) runs encode, decode and reassembly; the
  edge runner asserts the relay forwards `rpc~` with `s` intact, exactly as
  `rpc`; the Swift runner (`Chat2VectorTests`' sibling in `HarnessTests`)
  runs decode and reassembly. Hosts ship the splitter only after the iOS
  client ships reassembly, and the capability makes the order safe either way.

## Chat push pacing under the room quota

A chat room admits at most 300 pushes and 8 MiB per device in a fixed 60 s
window (`edge/src/chat-room.ts`). A streaming reply commits every 120 ms
(`STREAM_COMMIT_MS`), and each commit was one push: 500 a minute, so any reply
longer than about 36 s ran into the quota and its rows waited out the window.

`ChatClient` now paces itself (`crates/sync/src/chat_client.rs`):

- **Budget.** A token bucket over pushes (32 burst, 4 a second) and bytes
  (4 MiB burst, 3.5 MiB a minute) that every push spends, socket and HTTPS,
  fresh and replayed. No 60 s window can hold more than 272 pushes or 7.5 MiB
  (`the_push_budget_never_exceeds_the_room_quota_in_any_window`). The large
  byte burst lets a person's next edit go at once after a large paste or
  attachment.
- **Coalescing.** A batch never sent goes at once if no fresh push went in the
  last 250 ms; otherwise it waits for the end of that window, and every batch
  that arrives meanwhile goes with it.
- **What the 250 ms bound covers.** It holds while the budget has room and a
  socket is up. Past 32 pushes in quick succession, or 4 MiB, a push waits
  for the budget (a push every 250 ms, 3.5 MiB a minute). Batches left in the
  outbox from before a restart go first, at the budget's pace (about 17 s for
  100 of them): a fresh edit cannot pass them, because its operations depend
  on theirs, and a reader given it first would park it on missing history and
  fetch the checkpoint. With no socket, pushes go once per HTTPS sync cycle.
- **Merging.** When a fresh run is due, the sink replaces the run's adjacent
  outbox batches with one batch, in one transaction and at the first batch's
  place (`DocsStore::merge_chat_updates`). The engine's merged update is the
  doc's own export of exactly those operations
  (`merge_local_updates`, Loro `UpdatesInRange`); a reader importing it ends
  where importing the parts in order would. Four streaming commits of 387
  bytes merge to 135.
- **What never merges.** A batch already sent, or found in the outbox when
  the client started (an earlier client may have sent it), replays under its
  own id, so a lost ACK across a restart still adds no duplicate row. Merges
  only join adjacent batches, so nothing is reordered. The quota probe does
  not send a batch while it is being merged, and a merge that fails, panics
  or finds its batches moved leaves them ordinary batches again (or the
  merged batch in their place, matching the outbox), never stuck. A merged
  batch merged again keeps the whole chain of outbox ids it replaced.
- **Durability.** The store runs SQLite at `synchronous=NORMAL`, where a
  power loss can roll back a committed transaction. A rolled-back merge after
  its merged batch was sent would leave its parts to replay as a duplicate
  row (no change lost, only a row the room did not need). The merge commits
  with `synchronous=FULL`, one fsync per merge, at most a few a second.

Nothing on the wire changes meaning. A merged batch is an ordinary `push`
with a fresh `batchId`; the room acks or rejects it like any other, and the
own-push ACK walks the cursor by the same rule (`rowCursor` in
`protocol/chat2-vectors.json`, whose Rust runner passes unchanged). No frame
needs ordering against a push: rows are CRDT updates, ACKs name their batch,
and catch-up is driven by seq.

| Streaming reply, one commit per 120 ms for 120 s | main | paced |
|---|---:|---:|
| Pushes for 1000 commits | 1000 | 481 |
| Most pushes in any 60 s | 500 | 240 |
| Wait for a lone push | 0 ms | 0 ms |
| Longest wait for a push 50 ms after another | 0 ms | 200 ms |

## Relay keepalives

An idle client link carried a text `ping` and an `echo` every 10 s (12 frames
each way a minute), and the host link a ping every 10 s on top of every
client's echoes (24 each way with three clients). Both are now adaptive
(`harness_sync::socket::Keepalive`), and no deadline moved:

- **Client pings stop once the host echoes.** The echo crosses the
  client↔edge leg too and its answer feeds the silence lease, so the
  transport ping adds nothing. A host that never echoes keeps them.
- **Echoes go only into silence.** An echo goes once nothing from the host
  (an echo answer or any RPC frame) has proven the path for 10 s, checked
  ten times an interval. An idle link still echoes about every 10 s; a
  busy one sends none. The echo deadline stays 20 s after the last proof.
- **Host pings go only into silence, and at least every 15 s.** Client
  echoes arriving at the host already prove its socket. But the relay reads
  a host's liveness only from the timestamp its pings' auto-responses stamp
  (`HOST_LIVENESS_MS`, 75 s) and sends no pings of its own, so a host never
  goes 15 s without one. A host with no clients pings about every 10 s, as
  before.
- **A ping before every long send.** No text ping can go out while one
  fragmented message is on the wire (the pings between fragments are
  protocol pings, which the relay's liveness does not count). So the host
  pings right before a fragmented message unless one went in the last 5 s,
  and the relay's silence is the send itself: a single message of up to
  about 70 s keeps the host routable (5 MiB at 1 Mbit/s is about 42 s).
  Longer messages need the reply pieces above.
- **Unchanged:** the 25 s silence lease on both sockets, the 20 s echo
  deadline, the relay's 75 s window, and the document sync and registry
  sockets, which keep their fixed 15 s pings.

`crates/rpc/tests/relay_keepalive.rs` counts the frames and checks each kind
of dead link over real sockets on the real clock, with every relay clock
ten times faster (paused time could jump past a deadline while a frame sat
in the kernel): a dead client leg closes within the echo deadline, a dead
host leg behind a healthy client leg within the echo deadline, a dead host
socket is replaced within the silence lease plus the rejoin delay, and the
host's pings never stop for more than its maximum gap. The detection tests
pass on main and here. `a_long_send_keeps_host_pings_inside_the_relay_window`
(`device_room.rs`, in-memory sockets under paused time) sends a 55 s reply
25 s after a ping over a 64 KiB/s uplink: without the ping before the send
and with a 30 s gap the relay went 80.8 s without a host ping.

| WebSocket frames per idle minute, each way (bench) | main | adaptive |
|---|---:|---:|
| host link (three clients) | 24 | 20 |
| each client link | 12 | 5 to 6 |

## Compression: measured, not built

`relay_bench.rs` `compression_estimate` sends synthetic replies of the shapes
the relay carries through the fake relay, takes their bytes from the host
link's meter, and compresses the same reply line with deflate (the zlib-rs
backend the engine already links) and lz4. Pushes are Loro updates of a
synthetic reply streaming in. Throughput is input MB/s on one core of the
build machine, dependencies optimized as in every dev build.

| Payload | wire bytes | deflate-1 | deflate-6 | lz4 | deflate-6 MB/s | inflate MB/s |
|---|---:|---:|---:|---:|---:|---:|
| small reply | 68 | 97% | 97% | 109% | 5 | 23 |
| chat list, 200 rows | 35,141 | 31% | 17% | 36% | 199 | 1186 |
| transcript, 120 messages | 92,959 | 50% | 31% | 50% | 73 | 744 |
| file list, 1500 paths | 53,203 | 24% | 16% | 30% | 137 | 1438 |
| diff, 400 hunks | 44,545 | 18% | 13% | 22% | 197 | 1581 |
| image chunk, 384 KiB (base64) | 527,186 | 100% | 75% | 100% | 56 | 363 |
| push, one streaming commit | 117 | 82% | 82% | 93% | 15 | 84 |
| push, 40 commits merged | 1,485 | 70% | 50% | 79% | 66 | 238 |

(The prose is made up, with a skewed 2000-word vocabulary so it compresses
about as real text does. Small inputs' MB/s are per-call overhead.)

- **Relay replies over about 1 KiB: worth it.** JSON lists, diffs and
  transcripts shrink 3 to 8 times at deflate-6. A 93 KB transcript costs
  about 1.3 ms to compress and saves about 62 ms on a 1 MiB/s host uplink.
  Small replies do not shrink. An image chunk only loses its base64 overhead
  (25%), which sending its bytes unencoded would also save, at no CPU.
- **Chat pushes: not worth it.** A streaming commit is about 117 bytes and
  saves about 20. Rows are stored by the room and served to every reader, so
  compressing them means a chat2 frame change in the room and all three
  clients for that. Merging (above) already took the larger win.

Design for relay replies, a wire change, so not built: it rides the same
negotiation as reply pieces. A client that can inflate adds `"rpcz"` to the
caps in its first echo payload; a host compresses a reply line over 1 KiB to
connections that advertised it, with raw deflate, as kind `k: "rpcz"` (and
splits it into `rpc~` pieces after compressing, when both are agreed). Old
clients never advertise and never receive one; the relay forwards the kind
untouched. Vector cases: a compressed reply that inflates to a known line,
one that inflates past the reply cap (reject), and a corrupt stream (reject,
close the link). WebSocket permessage-deflate (RFC 7692) would compress each
hop at the socket layer instead, but neither tungstenite 0.24 nor, as far as
this repository shows, the relay's runtime negotiates it.

## Open findings, not fixed here

- **No stream sequence numbers or session epoch on the relay.** Inside one
  socket pair, TCP and the single relay hop keep frames in order and whole.
  Across a redial nothing is resumed: in-flight calls fail or time out, and a
  retried mutation can run twice (there is no idempotency key; uncertain RPC
  mutations are not replayed by design). One case is silent: when a new host
  session supersedes a live one, the relay tells clients nothing (it reports
  `host_closed` only when no live host remains, `webSocketClose` in
  `edge/src/device-room.ts`), so the client link stays open while the calls
  and streams it had in flight on the old host session are gone. Unary calls
  wait out their deadline; an open stream goes quiet with no error. The
  fake relay always reports `host_closed`, so the tests do not see this. A
  host session id in the echo answer, or per-stream sequence numbers, would
  let the client fail those calls at once.

## Scope and remaining limits

These measurements demonstrate lighter, successful document synchronization on
the stated impaired links. They do not prove a globally most reliable transport
or that every feature works on every aircraft network.

- Generic remote RPC/uploads still require WebSocket; preview uses WebRTC with
  STUN and lacks an HTTPS byte relay. Document HTTP fallback already exists.
- Relay end-to-end echo and room-probe deadlines are separate from transport
  liveness. Large RPC transfers and congested host legs need their own live
  measurements; document results cannot establish those guarantees.
- Swift/iOS lifecycle, sleep/wake, IP changes, authentication expiry, captive
  portals and actual packet loss/retransmission were not exercised here.
- Checkpoint Range resume still needs a strong content validator when content
  changes at the same sequence. HTTP retry ownership and stalled RPC consumer
  isolation remain separate issues.
- A proxy shaping decrypted bytes is not a physical airline network. Live
  requests here use dev auth and a test HTTP adapter with a 180-second timeout;
  production authentication and engine HTTP timeouts need separate coverage.
