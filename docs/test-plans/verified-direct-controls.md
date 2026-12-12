# Test plan: verify the caller of direct host controls

Scope: first-image attachment commit (#418), terminal controls (#421),
branch/worktree changes (#422), and the related direct `QueueCommand` boundary
(#423). This is the admission contract, not a test of a terminal, checkout,
attachment store or live peer. The current iOS dismissal path in
`FileMentions.dismissInput` uses the ledger alone; do not restore a second
send path to fix caller attribution.

## What can establish trust

- The host entry point is `EngineCore::relay_rpc_service`: the outer
  `RemoteRelayRpc` keeps non-forwardable methods local, then `RelayRpc` applies
  host preference and consent. `relay_caller_device` currently reads names
  from application input. [PR #459](https://github.com/justrach/nanoharness/pull/459)
  improves which label clients send; it does not verify the label. The
  DeviceRoom bearer and owner check select the account/host route;
  `device_room.rs` uses connection IDs to route virtual connections. Neither
  establishes which device owns a signing key.
- The edge's actual login-vault device API (`edge/src/vault-room.ts`) separates
  device registration, approval by an enrolled key, and signed mutations. Its
  first device bootstraps under account auth, and its directory is per user,
  not host-local. It is a useful precedent for the state machine, not an
  authority for direct host controls. `chat-room.ts::handleHello` stores
  advertised keys per chat room; chat2 attribution and its legacy modes must
  not enroll a caller here either. `GetDeviceIdentity` returns public keys,
  not an attestation or an enrollment decision.
- **Selected bootstrap:** start **Pair a device** in the host's existing
  Settings → Devices. Follow the in-person code comparison pattern of
  `browse_link::start_pair` and Settings → Accounts → Connected apps, not its
  loopback protocol or keys. A short-lived pairing session initiated on host
  local IPC lets the phone present its device ID and key and demonstrate
  possession. Both displays independently compute a confirmation fingerprint
  for the same account, host, candidate ID/key and pairing session. The user
  compares the displays and confirms the matching candidate on the host.
  Confirmation applies only to the exact candidate shown, consumes the
  pairing session, and is unavailable over the relay. A pairing request
  alone creates no ordinary action approval. Expiry, decline or a mismatch
  leaves trust unchanged. Reuse the host Settings surface and the local IPC
  boundary used by `ApproveRemoteAction`; add a **separate** enrollment
  operation, never another meaning for Allow once/Always allow.
- Store the verified device ID and public key in host-local state scoped to the
  locally authenticated workspace/account and host ID (use the local `Auth`
  identity and the engine's own device ID, not values from RPC params).
  Do not import ID-only approvals, sync directory entries, or vault
  enrollments as direct trust. A different key needs new confirmation;
  prior direct approvals and grants must not carry over. Keep the phone's
  signing key stable across launches in app-local protected storage (e.g.
  the existing Keychain helper). `Sync/DeviceCrypto.swift` has signing
  primitives for chat rows, not a direct-control proof or its key enrollment.

## Admission and client handoff

Keep the existing local-only and remote-off checks ahead of direct action
admission. Verify at the host boundary, before `RelayRpc` looks up direct
consent, spends a grant, parks an action or calls the inner service. Carry a
verified caller as typed context created only by verification against the
host-local binding. A proof must cover the exact target/account and operation
(method and application inputs) in a direct-control domain. Use a fresh
host-bound context and a single-use proof per request, including the initial
terminal subscription. Check freshness and consume proofs atomically so a
repeat, including across reconnect or restart, cannot dispatch twice. A
verified and enrolled caller can then seek **ordinary action consent**;
Always allow and Allow once are scoped to that binding, and neither removes
the need for a fresh proof. Allow once still admits only one fresh, matching
retry, with the same method and request input but a new proof. Host-local IPC
and chat2 drain are separate paths. Do not turn `Arrival::Relay` into
`Arrival::LocalApp`, including for an enrolled phone.

The iOS cut-in is the common `DeviceRelayClient.callOnce` / `stream` send
path; `WorkspaceStore.relay(for:)` creates a client for the *target* device.
Preserve that distinction for uploads, SwitchRef/CreateWorktree and callers
that construct clients directly (terminal). Use the same contract for engine
forwarding of scoped methods. Never retry without the proof; distinguish
unpaired/verification failure from ordinary consent or remote control off.
Tell the phone which host to pair on or where to approve an action, as
appropriate. A refused upload keeps the draft intact; a refused branch
switch or worktree request must not change the iOS checkout selection. Do not
use readiness/status probes or `deviceAllowed` as proof. Clients without
pairing support cannot use these scoped controls on an enforcing host.

## Cases

**Written** calls the actual in-process host wrappers and a counting stub;
its registry is memory-only. **Next** needs the new pairing/proof seam. Use
synthetic keys and an injected clock, with a recording service in place of
real operations. No live endpoints, credentials, terminals, repositories,
attachments or user prefs are needed for either set.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| VDC-1 | A new phone names itself without proof; remote control is on (`UploadCommit`, terminal open/write/resize/close, `SwitchRef`, `CreateWorktree`, `QueueCommand`) | Refused; zero inner calls; no Allow once/Always allow candidate | host gate | Written: `label_only_direct_actions_do_not_enter_the_consent_queue` |
| VDC-2 | Requests those actions with remote control off, then probes readiness | Actions receive the off verdict, no inner calls or approvals; readiness still works | host gate | Written: `direct_control_off_denies_actions_and_preserves_liveness` |
| VDC-3 | Asks the relay to change remote control or resolve an approval, with remote control on | Explicitly local-only; no inner calls or approvals | host gate | Written: `host_local_settings_are_not_exposed_by_remote_control` |
| VDC-4 | Has only an authenticated account, a routing/host ID, a claimed device label, a chat2-room or vault key record, or an old ID-only action approval | No direct caller or consent is inferred; no dispatch, grant consumption or action approval | verifier | Next: `routing_and_legacy_state_do_not_enroll_devices` |
| VDC-5 | Pairs on the designated host, proves key possession, and confirms the matching value via host-local Settings | Only the shown key is bound to that account/host/device; pairing registers no action approval and runs nothing | enrollment, UI | Next: `local_pairing_pins_the_confirmed_key_without_action_consent` |
| VDC-6 | Does not confirm locally, declines, lets a pairing lapse, or sees a mismatched value | No binding changes; a remote request cannot resolve pairing; a consumed/cancelled pairing session cannot resolve again | enrollment, UI | Next: `only_a_live_matching_pair_can_be_confirmed_locally` |
| VDC-7 | Restarts the same account/host; then switches account, tries a second host, removes the binding, or rotates the device key | Binding survives only in the original scope; a removed key is denied; a replacement needs confirmation and fresh direct consent | state | Next: `paired_keys_persist_without_crossing_host_or_account_scope` |
| VDC-8 | Provides fresh matching proof from the enrolled key but no action consent | A normal action approval can be parked, using verified identity; the action does not run | admission | Next: `verified_first_action_can_ask_for_consent` |
| VDC-9 | Provides a proof that does not match the enrolled key, the intended host/account or the requested method/input | No verified caller, no dispatch or ordinary action approval; existing grants are not spent | verifier | Next: `proof_must_match_binding_target_and_action` |
| VDC-10 | Uses an expired, already consumed or prior-link proof (including two simultaneous checks) | The proof cannot admit another action; a fresh matching proof can proceed under normal consent | verifier | Next: `proof_freshness_is_checked_once_per_request` |
| VDC-11 | Chooses Allow once for a verified non-terminal request and retries | Only one fresh retry of the same request from the same binding dispatches; changed input and unverified requests do not spend it; expiry or switching off clears it | admission | Next: `allow_once_requires_fresh_proof_and_is_spent_by_one_exact_retry` |
| VDC-12 | Chooses Always allow for an enrolled phone and sends fresh calls or opens a terminal subscription | Matching calls reach the stub; enrollment or a previous verified call alone cannot authorize a subsequent unary/stream request; terminals still offer no Allow once | admission, stream | Next: `always_allow_keeps_proof_required_for_terminal_and_unary_calls` |
| VDC-13 | Uses valid proof and approval with remote control off, or requests a method already local-only | Off still denies scoped actions; local-only methods and enrollment confirmation stay local even with proof | host gate | Next: `verified_caller_cannot_bypass_off_or_local_only` |
| VDC-14 | A verified phone tries to answer/dismiss a host-only MCP proposal via `QueueCommand` | Existing local-arrival restriction is preserved; iOS ledger-only dismissal does not gain a parallel direct send | arrival, iOS | Next: `verified_queue_command_preserves_host_only_questions`; retain the dismissal ledger tests |
| VDC-15 | Sends a unary or streaming request via the iOS relay client; receives a pairing/consent/off refusal | Proof uses the phone key and the selected host; refusal reaches the caller with the right remedy and no claimed success; an image/checkout remains recoverable | client, view model | Next: `testDirectControlUsesThePhoneKeyAndKeepsTheHostRefusal` |

## Base run

From the repository root, run the harness-engine test target only:

```sh
CARGO_TARGET_DIR="$PWD/target" CARGO_PROFILE_TEST_DEBUG=0 CARGO_INCREMENTAL=0 \
  scripts/heavy-build.sh cargo test --locked --offline -j 2 \
  -p harness-engine --test verified_direct_controls
```

The test-author run was bounded to nine minutes including build-queue wait.
It compiled on `11c02864` with engine/RPC admission source matching
`origin/main` (`b61fe3fa`). The result was **2 passed, 1 failed** (exit 101).
All eight synthetic requests in VDC-1 were refused before dispatch, but
each left an ordinary consent candidate on the unmodified host gate.
VDC-2 and VDC-3 passed. The compiled test binary reproduced the
same result in 20/20 runs. Proof, enrollment, and UI/simulator cases await
their respective implementation seams.
