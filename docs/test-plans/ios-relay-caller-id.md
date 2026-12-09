# Test plan: the iPhone names itself on every relayed request (#418, #421, #422)

A computer with **Allow remote control** on asks for approval the first time
another device runs a gated method (`UploadCommit`, `OpenTerminal`,
`WriteTerminal`, `ResizeTerminal`, `CloseTerminal`, `SwitchRef`,
`CreateWorktree`, `QueueCommand`, ...). It reads the calling device only from
the request's params: `relayDeviceId`, then `fromDevice`, `deviceId`,
`entry.issuedBy` (`crates/engine/src/rpc.rs` `relay_caller_device`). The
relay's `from` header is a connection id, not a device. A gated call naming no
device is refused outright as `UnidentifiedCaller`
(`crates/rpc/src/remote_control.rs` `admit_relay_caller`), with nothing to
approve:

> This action wasn't run: Studio Mac couldn't tell which device sent it, so it
> can't be approved. Update CodeGraff on this device, then try again.

The iPhone's `DeviceRelayClient.callOnce` and `stream` send params exactly as
each call site builds them, and no call site except `GetRemoteControl` (#407)
names the phone. So every gated call from the phone to a computer is refused:
the first image of a new chat (#418, `UploadCommit`), a terminal (#421), a
branch switch (#422, `SwitchRef`), a worktree (`CreateWorktree`, whose refusal
`WorkspaceStore` also swallows with `try?`), and a dismissed question
(`QueueCommand`).

The fix: `DeviceRelayClient` stamps this phone's own id (`config.deviceId`,
never the host id it dials) on every call and stream, centrally, by one pure
rule shared with the computer's engine, and `CreateWorktree` reports a refusal.

## Prior work

- #179 and the remote-hardening work added the first-action gate and the
  unidentified-caller refusal. Not changed here; RC-ID-10 and RC-ID-11 guard it.
- #206 stamped `relayDeviceId` on engine-to-engine attachment forwarding
  (`doc_host.rs` `relay_command_params`, `upload_chunk_params`,
  `upload_commit_params`). The engine's generic `EngineRpc::forward`
  (`crates/engine/src/rpc.rs`, device-addressed calls from the computer) also
  stamps it inline.
- #407 (#379) added `RemoteControlGate.callerParam = "relayDeviceId"` and stamps
  it on `GetRemoteControl` only.
- No open or merged PR covers the phone's other calls (searched 2026-12-09).

## The rule (`apps/parity/vectors/relay-caller.json`)

What the desktop does today (`EngineRpc::forward`): if params are an object
and do not carry a non-empty string `relayDeviceId`, insert this computer's
id; otherwise leave them. It never overwrites a non-empty caller, leaves
non-object params alone, and stamps even an empty own id.

The shared rule keeps that, and tightens the two blank cases:

1. Params that are not a JSON object (null, array, string, number) go as they
   are.
2. An object that already names a **usable** caller under `relayDeviceId`
   keeps it (the desktop's forward never overwrote one; on the phone only
   `GetRemoteControl` sets it, to the phone's own id).
3. Otherwise `relayDeviceId` is set to this device's id, replacing an empty,
   blank, `"unknown"`, null or non-string value.
4. If this device's own id is not usable, the params go as they are: no
   client sends a blank caller. For `""` this is the same to the engine as
   stamping `""` (it skips empty values). A whitespace-only id was read as an
   identified device (`relay_caller_identified` only checked empty and
   `"unknown"`) and parked an approval row nobody could recognise; the engine
   now refuses it as unidentified too (decision 3, RC-ID-21).
5. **Usable** means non-empty after trimming whitespace and not `"unknown"`.
   A usable id is sent exactly as given, never trimmed.
6. Every other key is payload and never changes. In particular a `deviceId`
   or `fromDevice` the payload carries (the phone's side-chat `Mutate
   createChat` names the **host** as `deviceId`) is kept, and never copied
   into `relayDeviceId`. Without the stamp, the engine falls back to that
   payload `deviceId` and treats the host as the caller; the stamp outranks
   it (RC-ID-12).

Pure functions: `harness_rpc::stamp_relay_caller(params, device_id)` in Rust,
`RelayCaller.stamp(_:deviceId:)` (typed, what `DeviceRelayClient` uses) and
`RelayCaller.stamp(json:deviceId:)` (any JSON value, what the vector holds) in
Swift. Both run the same vector.

## Pieces

| Piece | Where | What |
|---|---|---|
| Engine rule | `crates/rpc/src/remote_control.rs` | `RELAY_CALLER_PARAM`, `stamp_relay_caller` (stub: returns params unchanged), exported from `crates/rpc/src/lib.rs` |
| Engine forward (implementer) | `crates/engine/src/rpc.rs` `EngineRpc::forward` | replace the inline stamp with `harness_rpc::stamp_relay_caller(params, self.doc_host.device_id())` |
| Phone rule | `apps/ios/Harness/Sync/RelayCaller.swift` | `RelayCaller.param`, `.unknownCaller`, `stamp(_:deviceId:)`, `stamp(json:deviceId:)` (stubs: return params unchanged) |
| Phone client (implementer) | `apps/ios/Harness/Sync/DeviceRelayClient.swift` | `callOnce` and `stream` send `RelayCaller.stamp(params, deviceId: config.deviceId)`. `self.deviceId` is the **host** it dials; never stamp that |
| Worktree outcome | `apps/ios/Harness/Sync/WorkspaceStore.swift` | `WorktreeCreation { created(path:), refused(String) }`; `createWorktree` returns it (stub: still `try?`, so a refusal is `.refused("")`). `AppModel.createWorktree` maps it back to `String?` (no view calls it today) |
| Vector | `apps/parity/vectors/relay-caller.json` | 25 cases; listed in `apps/parity/README.md` |

## Cases

| Id | The phone or caller | Then | Layer | Test | Now |
|---|---|---|---|---|---|
| RC-ID-1 | Sends a call with its own params | `relayDeviceId` is the phone's id; nothing else changes | rule, vector | `RelayCallerTests.testTheRuleNamesThisPhoneOnAPlainCall`, `ParityTests.testTheRelayCallerRuleMatches`, `the_relay_caller_vector_matches_the_engine` | fails |
| RC-ID-2 | Sends each gated method (`UploadCommit`, the four terminal calls, `SwitchRef`, `CreateWorktree`, `QueueCommand`) and a `Mutate` through `DeviceRelayClient.call` | Each frame on the wire names the phone, never the Mac it dials, and its own params are unchanged | client (loopback relay) | `RelayCallerTests.testEveryGatedCallNamesThisPhone` | fails |
| RC-ID-3 | Opens a stream (`SubscribeTerminal`) | Its frame names the phone | client (loopback relay) | `RelayCallerTests.testAStreamNamesThisPhone` | fails |
| RC-ID-4 | Sends params whose payload `deviceId` names the Mac | `relayDeviceId` is the phone, the payload `deviceId` is kept, and the engine identifies the phone | rule, vector, engine rule | `testThePayloadDeviceIdNeverStandsInForThePhone`, `a_stamped_request_is_identified_as_the_device_that_stamped_it`, vector "a payload deviceId naming the host ..." | fails |
| RC-ID-5 | Sends a call that already names a device (`GetRemoteControl`, or another id) | Kept as it is; `GetRemoteControl` still goes out with exactly `{relayDeviceId: phone}` | rule, vector, client | `testTheRuleKeepsACallThatAlreadyNamesADevice`, `testTheRemoteControlCheckStillNamesOnlyThisPhone`, vector | guard (passes) |
| RC-ID-6 | Sends a call whose `relayDeviceId` is empty, blank, `"unknown"`, null or a number | Replaced with the phone's id | rule, vector | `testTheRuleReplacesACallerTheHostCouldNotIdentify`, vector | fails |
| RC-ID-7 | Has no usable id of its own (`""`, blank, `"unknown"`) | Nothing is stamped, a payload `deviceId` is not borrowed, and on the wire no frame carries `relayDeviceId` | rule, vector, client | `testTheRuleStampsNothingWithoutAUsableId`, `testAPhoneWithoutAUsableIdSendsNoCaller`, vector | guard (passes) |
| RC-ID-8 | Sends params that are not an object | They go as they are | rule, vector | `testNonObjectParamsGoAsTheyAre`, vector | guard (passes) |
| RC-ID-9 | — | The key is `relayDeviceId`, the same as `RemoteControlGate.callerParam`; the placeholder is `"unknown"`, the engine's `UNKNOWN_CALLER` | rule, vector | `testTheCallerKeyIsTheRemoteControlGatesKey`, both vector runners | guard (passes) |
| RC-ID-10 | Sends each gated method to a computer with remote control on, naming no device, `""` or `"unknown"` | Refused as unidentified; nothing parks; the handler never runs | engine | `phone_gated_calls_naming_no_usable_device_are_refused_and_park_nothing` | guard (passes) |
| RC-ID-11 | Sends each gated method naming the phone | Unapproved: "needs approval", one row per method under the phone, nothing runs. After Always allow: each runs, and the handler gets the phone's params without `relayDeviceId` | engine | `phone_gated_calls_naming_the_phone_reach_approval_and_then_run` | guard (passes) |
| RC-ID-12 | Sends a gated call naming the phone whose payload `deviceId` names the Mac | The approval row names the phone | engine | `a_relay_device_id_outranks_a_payload_device_id` | guard (passes) |
| RC-ID-13 | Sends each gated method (and `DiscardWorkingTree` with a payload `deviceId` of the Mac), stamped by the shared rule | Each reaches approval as the phone, none is unidentified | engine + rule | `phone_calls_stamped_by_the_shared_rule_reach_approval_as_the_phone` | fails |
| RC-ID-14 | Sends an image (#418): chunks, then the commit | Every `UploadChunk` and the `UploadCommit` name the phone; the path comes back | client (loopback relay) | `testAnImageUploadNamesThisPhoneOnEveryChunkAndTheCommit` | fails |
| RC-ID-15 | Has its upload commit refused | The send fails with the host's words | client | `testARefusedUploadCommitThrowsTheHostsWords` | guard (passes) |
| RC-ID-16 | Switches a branch on a Mac-hosted checkout (#422) | The `SwitchRef` frame names the phone; no error | store (loopback relay) | `testSwitchingABranchNamesThisPhone` | fails |
| RC-ID-17 | Has a branch switch refused | `switchRef` returns the host's words | store | `testARefusedBranchSwitchSaysWhy` | guard (passes) |
| RC-ID-18 | Creates a worktree | The `CreateWorktree` frame names the phone; `.created(path:)` | store (loopback relay) | `testCreatingAWorktreeNamesThisPhoneAndReturnsItsPath` | fails |
| RC-ID-19 | Has a worktree refused | `.refused(<the host's words>)`, not swallowed | store | `testARefusedWorktreeSaysWhy` | fails |
| RC-ID-20 | Creates a worktree while the host can't be reached | `.refused(<a non-empty reason>)` | store | `testAnUnreachableWorktreeSaysWhy` | fails |
| RC-ID-21 | Sends each gated method naming a whitespace-only device (`" "`, `" \t\n"`, a no-break space) | Refused as unidentified; nothing parks; the handler never runs; the blank id is never approved, offered Allow once, or told whether its prompts would run | rule, engine | `a_blank_caller_is_unidentified`, `phone_gated_calls_naming_a_blank_device_are_refused_and_park_nothing` (added by the implementer) | fails |
| RC-ID-22 | The computer forwards a call (naming no caller, `""`, blank, `"unknown"`, null, or another device) and a stream to another computer | On the wire every forwarded call names this computer, except the one already naming another device, which keeps it; the forwarded stream names this computer too | engine (fake device room) | `forward_names_this_computer_on_every_call_and_stream` (added by the breaker) | fails on `main` for blank and `"unknown"` (kept as sent), passes on the implementation |
| RC-ID-23 | Has a call dropped by the host leg and retried, then opens a stream that is dropped and opened again on the new link | Every attempt of the call and both stream frames name the phone | client (loopback relay) | `testARetriedCallAndAStreamAfterAReconnectNameThisPhone` (added by the breaker) | fails on `main` |
| RC-ID-24 | Names a caller, or has an id of its own, made only of non-ASCII whitespace (no-break, ideographic, em space, next line, line separator) | The phone and the computer read it the same way: such a caller is replaced, such an own id stamps nothing | rule, vector | three vector cases "... non-ASCII whitespace ...", "... next-line and line-separator ..." (added by the breaker) | fails on `main` (the stub stamps nothing) |

The terminal (#421) is covered by RC-ID-2, RC-ID-3 and RC-ID-11: the terminal
view calls `DeviceRelayClient` directly, so the central stamp covers it.

## Decisions and open questions

1. **Keep an explicit caller.** The desktop's forward keeps a non-empty
   `relayDeviceId`; the shared rule does too, but only a usable one. The caller
   id is self-asserted either way (the device room admits only the account's
   own signed-in clients), so overwriting adds no security; keeping lets
   `RemoteControlGate.params` stay as it is.
2. **Desktop drift.** After the implementer switches `EngineRpc::forward` to
   `stamp_relay_caller`, the desktop stops stamping `""` for an empty own id
   and starts replacing a blank or `"unknown"` caller. No test here drives
   `forward` itself (it needs a live link cache); the vector pins the rule
   both sides call.
3. **The engine reads a whitespace-only caller as identified**
   (`relay_caller_identified`). Decided by the reviewer: the engine treats it
   as unidentified. `relay_caller_identified` now trims before its empty
   check, so "identified" on the host and "usable" in the shared rule are one
   definition (RC-ID-21).
4. **Engine fallback keys.** Without a stamp, the engine takes a payload
   `deviceId` as the caller (RC-ID-4). This change makes every phone call
   outrank it; removing the fallback is out of scope.
5. **Refusal wording.** The unidentified text still says "Update CodeGraff on
   this device" (#418 notes it is misleading). Out of scope here; with the
   stamp, an up-to-date phone no longer reaches it.
6. **What the person sees** for a refused worktree: no view calls
   `createWorktree` today, so this change stops at the store reporting it.
7. `LocalEngineSimulatorHost` (Debug only, local IPC to an engine on this
   Mac) is not a relay and is not stamped.

## Commands

Rust, from the repository root:

```bash
export CARGO_TARGET_DIR=$PWD/target CARGO_PROFILE_DEV_DEBUG=0 CARGO_INCREMENTAL=0
scripts/heavy-build.sh cargo test -p harness-rpc --lib remote_control
scripts/heavy-build.sh cargo test -p harness-engine --test remote_control
rustfmt --edition 2024 --config skip_children=true --check crates/rpc/src/remote_control.rs crates/rpc/src/lib.rs crates/engine/tests/remote_control.rs
```

iOS (one simulator for this worktree, booted, `xcrun simctl bootstatus <udid> -b`):

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scripts/heavy-build.sh xcodebuild test -project apps/ios/Harness.xcodeproj -scheme Harness \
  -destination "platform=iOS Simulator,id=<udid>" -derivedDataPath $PWD/target/ios-dd \
  -resultBundlePath $PWD/target/unit.xcresult -parallel-testing-enabled NO \
  -only-testing:HarnessTests/RelayCallerTests -only-testing:HarnessTests/ParityTests
xcrun xcresulttool get test-results summary --path target/unit.xcresult
```

The relay tests run `FakeRelayHost`, a loopback WebSocket listener inside the
test process (`127.0.0.1`, local only). Nothing leaves the simulator.

## Results on the test author's commit

| Run | Command | New tests | Fail | Pass (guards) | Existing tests in the run |
|---|---|---|---|---|---|
| harness-rpc | `cargo test -p harness-rpc --lib remote_control` | 2 | 2: `the_relay_caller_vector_matches_the_engine` (14 of 25 cases, first "empty params gain this device: got {}, want {"relayDeviceId":"phone-synthetic"}"), `a_stamped_request_is_identified_as_the_device_that_stamped_it` | 0 | 15 pass |
| harness-engine | `cargo test -p harness-engine --test remote_control` | 4 | 1: `phone_calls_stamped_by_the_shared_rule_reach_approval_as_the_phone` ("UploadCommit: This action wasn't run: the computer you're connecting to couldn't tell which device sent it ...") | 3: RC-ID-10, RC-ID-11, RC-ID-12 | 18 pass |
| iOS unit | `-only-testing:HarnessTests/RelayCallerTests -only-testing:HarnessTests/ParityTests` | 19 (18 in `RelayCallerTests`, plus `testTheRelayCallerRuleMatches`) | 11: `testTheRuleNamesThisPhoneOnAPlainCall`, `testThePayloadDeviceIdNeverStandsInForThePhone`, `testTheRuleReplacesACallerTheHostCouldNotIdentify`, `testEveryGatedCallNamesThisPhone`, `testAStreamNamesThisPhone`, `testAnImageUploadNamesThisPhoneOnEveryChunkAndTheCommit`, `testSwitchingABranchNamesThisPhone`, `testCreatingAWorktreeNamesThisPhoneAndReturnsItsPath`, `testARefusedWorktreeSaysWhy`, `testAnUnreachableWorktreeSaysWhy`, `ParityTests.testTheRelayCallerRuleMatches` | 8: RC-ID-5 (x2), RC-ID-7 (x2), RC-ID-8, RC-ID-9, RC-ID-15, RC-ID-17 | 38 `ParityTests` pass |

`RelayCallerTests` ran 20 times (`test-without-building -test-iterations 20`):
the same 10 failed and the same 8 passed every time.

The loopback host binds `127.0.0.1` with `requiredLocalEndpoint`. Don't use
`acceptLocalOnly`: in the simulator it resets every connection, which shows up
as "Not connected to the device".

## Results with the implementation

| Run | Command | Result |
|---|---|---|
| harness-rpc | `cargo test -p harness-rpc` | every target passes; the lib's 56 include the vector runner, RC-ID-4 and RC-ID-21 |
| harness-engine | `cargo test -p harness-engine --test remote_control` | 23 pass, RC-ID-10 to RC-ID-13 and RC-ID-21 among them |
| harness-engine | `--test device_routing`, `--test relay_delivery` | pass |
| iOS unit | `-only-testing:HarnessTests/RelayCallerTests -only-testing:HarnessTests/ParityTests -only-testing:HarnessTests/RemoteControlGateTests` | 93 pass |
| iOS unit, repeated | `test-without-building -test-iterations 20 -only-testing:HarnessTests/RelayCallerTests` | 360 of 360 pass |

RC-ID-21 was added by the implementer as a failing test first (its own
commit), then fixed: before the fix, a gated call naming `" "` parked an
approval row ("needs approval") instead of being refused as unidentified.

## Breaker

### Mutation pass

Each mutant was applied alone in this worktree, the narrow tests run, then
reverted (`git checkout -- <file>`). Rust: `cargo test -p harness-rpc --lib
remote_control`, `-p harness-engine --test remote_control`, `--test
device_routing`. iOS: `RelayCallerTests` and `ParityTests`.

| # | Mutant | Where | Result | Killed by |
|---|---|---|---|---|
| R1 | Always overwrite an existing caller | `stamp_relay_caller` | killed | vector runner |
| R2 | Never stamp | `stamp_relay_caller` | killed | vector runner, `a_stamped_request_is_identified_as_the_device_that_stamped_it` |
| R2f | `forward` never stamps | `EngineRpc::forward` | killed | `target_device_id_routes_over_the_relay`, `terminal_stream_proxies_over_the_relay`, `workspace_file_surface_proxies_over_the_relay` |
| R3 | `forward` stamps the target's id, not its own | `EngineRpc::forward` | killed | the same three |
| R4 | `forward` stamps calls but not streams | `EngineRpc::forward` | **survived**, now killed | `forward_names_this_computer_on_every_call_and_stream` (RC-ID-22) |
| R5a | A blank or `"unknown"` existing caller counts as usable | `stamp_relay_caller` | killed | vector runner |
| R5b | A blank or `"unknown"` own id counts as usable | `stamp_relay_caller` | killed | vector runner, RC-ID-4 |
| R6 | Trim the id that is sent | `stamp_relay_caller` | killed | vector runner |
| R7 | Drop the trim in `relay_caller_identified` | `remote_control.rs` | killed | `a_blank_caller_is_unidentified`, vector runner |
| R8 | Payload `deviceId` outranks `relayDeviceId` | `relay_caller_device` | killed | `a_relay_device_id_outranks_a_payload_device_id`, RC-ID-13 |
| R9 | Pass `relayDeviceId` through to the handler | `RelayRpc::handle` | killed | `phone_gated_calls_naming_the_phone_reach_approval_and_then_run`, `allow_once_is_withdrawn_when_remote_control_goes_off_and_expires` |
| S1 | Always overwrite an existing caller | `RelayCaller.stamp` | killed | vector, `testTheRuleKeepsACallThatAlreadyNamesADevice` |
| S2 | Never stamp | `RelayCaller.stamp` | killed | 50 failures |
| S2b | `callOnce` sends params unstamped | `DeviceRelayClient` | killed | RC-ID-2, 14, 16, 18 |
| S3 | Stamp the host dialled instead of the phone | `DeviceRelayClient` | killed | RC-ID-2, RC-ID-16 and others |
| S4 | Stamp calls but not streams | `DeviceRelayClient.stream` | killed | `testAStreamNamesThisPhone` |
| S5 | Any non-empty id is usable | `RelayCaller.usable` | killed | 18 failures |
| S6 | Trim the id that is sent | `RelayCaller.stamp` | killed | vector |
| S7 | Drop the trim in `usable` | `RelayCaller.usable` | killed | vector, RC-ID-6, RC-ID-7 |
| S8 | Payload `deviceId` outranks the phone's id | `RelayCaller.stamp` | killed | vector, RC-ID-2, RC-ID-4 |
| S10 | `createWorktree` swallows the host's words | `WorkspaceStore` | killed | `testARefusedWorktreeSaysWhy` |
| S11 | Stamp only a call's first attempt, not its retries | `DeviceRelayClient.call` | **survived**, now killed | `testARetriedCallAndAStreamAfterAReconnectNameThisPhone` (RC-ID-23) |
| S12 | `usable` trims ASCII whitespace only | `RelayCaller.usable` | **survived**, now killed | the RC-ID-24 vector cases |

23 tried, 20 killed by the existing tests, 3 survived; each survivor now
has a test that fails with it and passes without it. None is equivalent.

### Attack pass

- **A caller that used to be right, now different (a).** Before this change
  the phone sent no `relayDeviceId` (only `GetRemoteControl` did), so the host
  read the payload: the only iOS calls carrying a payload `deviceId` are
  `Mutate createChat` and `Mutate createSpace`, where it names the Mac, and
  `Mutate` is not gated. No iOS call carries `fromDevice` or `entry.issuedBy`.
  No path that named the phone correctly now names something else.
- **The desktop's forward (b),** old inline rule against the shared one:
  absent, `""`, null or a number: both stamp this computer. Another device's
  id: both keep it. `" "` or `"unknown"`: the old rule kept it (refused as
  unidentified), the new one stamps this computer; only a local IPC client can
  put a caller in a forwarded request, and one could already get this
  computer's id by leaving the key out, so nothing new is admitted. No
  first-party client sends `relayDeviceId` to the engine. An own id that is
  `""`: the old rule stamped `""`, which `relay_caller_device` skips as if
  absent, so the host sees the same thing. An own id of `" "` or `"unknown"`
  would now stamp nothing and let the host read the payload keys; the engine
  never has one: `load_or_create_device_id` (`crates/engine/src/lib.rs`)
  trims the stored id, replaces an empty one, and generates ids with
  `new_id()`. RC-ID-22 pins
  these cases on the wire.
- **Leaks (c).** `RelayRpc::handle` removes `relayDeviceId` before any handler
  runs, for calls and streams alike (streams go through the same `handle`), and
  the Allow once digest is taken after the removal. A forwarded request carries
  the forwarding computer's id by design. The debug-only
  `LocalEngineSimulatorHost` talks to the local engine socket, which has no
  gate, and sends no caller.
- **No usable id on the phone (d).** `AppModel.deviceId` creates `ios-<8 hex>`
  on first use, so the phone always has one; signed out, there is no relay.
- **Retries and reconnects (e).** The stamp is made per attempt in `callOnce`
  and per `stream` call, so retries and a stream opened again after a
  reconnect keep it (RC-ID-23).
- **The remote-control gate (f).** `GetRemoteControl` still goes out with
  exactly `{relayDeviceId: phone}` (RC-ID-5); `RemoteControlGateTests` pass.
- **Approval rows (g).** Every frame names `config.deviceId`, one value for the
  life of the install, so upload chunks, the commit and the terminal calls all
  park and approve under the same id (RC-ID-11, RC-ID-14).
- **Other senders (h).** `ChatRoomClient` and `RegistryClient` send no
  ControlRpc. Chat2 commands carry `issuedBy` = the phone in the doc and are
  admitted by `admit_remote_command`, unchanged. `SetAutonomy` is local-only
  whoever sends it. The watch app and widgets send no relayed calls.
- **Not unified, equivalent.** `doc_host.rs` builds its own relayed
  `RelayCommand`, `UploadChunk` and `UploadCommit` params with
  `relayDeviceId` = this computer's id. They build fresh params, so the
  shared rule would give the same result.

The id is still asserted by the sender within the account: see #421.
