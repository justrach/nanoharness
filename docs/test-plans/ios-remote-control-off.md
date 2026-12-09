# Test plan: the iPhone explains and blocks prompts when the host's remote control is off (#379)

Issue #379: the iPhone accepts a prompt for a chat hosted on a computer whose
**Settings → Devices → Allow remote control** is off, then shows "Waiting for
<host> to start it" with no reason. The issue's Fix section is the
specification:

- Connect first. When the chat's host confirms remote control is off, the
  composer shows **Remote control is off** and tells the person to turn on
  **Settings → Devices → Allow remote control** on that computer.
- New prompts and follow-ups can't be submitted in that state. Drafts, history
  and navigation stay. No sent bubble is added and the blocked prompt isn't
  queued.
- The host's setting is checked again when the composer opens, when the app
  returns to the foreground, and on **Check again**.
- A confirmed off is told apart from an offline or unreachable host (today's
  waiting behaviour and wording) and from not knowing yet (never block on an
  unknown).
- The host's own checks and the approval flow for requests already pending are
  unchanged. The phone's gate is a courtesy, never the enforcement.

## Prior work

- #179 (`cursor/remote-control-default-off-768b`) made remote control off by
  default and added the relay admission in `crates/rpc/src/remote_control.rs`.
  It already lets `GetRemoteControl` through the host relay while remote
  control is off (`relay_probe_method`), "so a phone can see the setting".
  Nothing on the phone calls it.
- #180 (`cursor/remote-hardening-stack-768b`) and the `fix/remote-approval-allow-once`
  work added Allow once, Always allow, the refusal texts ("Remote control is off
  on <host>. On <host>, turn on Settings → Devices → Allow remote control, then
  try again.") and the unidentified-caller refusal. This change builds on that
  admission and doesn't touch it.
- #243 is a different bug (the reply finished but the phone still says
  "Waiting for host"). Not covered here.
- No open or merged pull request covers #379.

## How the phone can learn the setting

The phone sends a prompt as a chat2 `run`/`steer` command in the chat's doc
(`SessionStore.queueCommand`), never through a relay RPC. The host drains it
through `DocHost::park_unapproved_remote` → `harness_rpc::admit_remote_command`,
which runs it when remote control is on **or the command was approved once or
the device is on the Always allow list**, and otherwise parks it for a person
on the host.

The phone can already ask `GetRemoteControl` over the host relay
(`workspace.relay(for: chat.deviceId).call(...)`); the relay serves it while
remote control is off. Its reply is `{ "enabled": bool }`. That isn't enough:
**a phone the person has chosen Always allow for runs prompts with remote
control off** (checked on this branch's base; `get_remote_control_tells_a_device_whether_its_prompts_would_run`
pins it). A phone that blocked on `enabled: false` alone would break a setup
that works today.

So the smallest host addition is one field on the relay's reply:

- Over the host relay, `GetRemoteControl` answers
  `{ "enabled": bool, "deviceAllowed": bool }`, where `deviceAllowed` is the
  value `RelayRpc::handle` already computes as `approved` (a cloud sandbox, or
  an identified caller on the Always allow list). A request naming no device
  this computer could approve (no id, or `unknown`) gets `{ "enabled": bool }`
  only. Local IPC (the desktop's own Settings) keeps `{ "enabled" }` exactly.
- The rule is the pure `harness_rpc::relay_remote_control_status(remote_control, caller_id, caller_approved)`
  (stub: never says `deviceAllowed`); `RelayRpc` adds it for `GetRemoteControl`.
- The phone names itself with `relayDeviceId: <its device id>`, the id it
  stamps as `issuedBy` on its commands and the one Always allow records. Today
  the phone sends no caller id on relay calls.
- The host's display name comes from the registry's device row, which the
  phone already has (`AppModel.deviceName`). The reply doesn't carry it.
- Nothing is admitted by the answer, nothing is parked by asking, and the
  admission functions are unchanged.

## Shape

| Piece | Where | What |
|---|---|---|
| Host reply rule | `crates/rpc/src/remote_control.rs` | `RelayRemoteControlStatus { enabled, deviceAllowed? }`, `relay_remote_control_status` (stub) |
| Host wiring | `crates/engine/src/rpc.rs` `RelayRpc::handle` (implementer) | for `GetRemoteControl`, reply with the status for the caller |
| Shared vector | `apps/parity/vectors/remote-control-gate.json` | the host's replies, how the phone reads replies and errors, the decision table, the copy, the method, the caller key, the timeout, the stale window |
| Phone rule | `apps/ios/Harness/Sync/RemoteControlGate.swift` | `RemoteControlAnswer`, `RemoteControlCheck`, `ComposerGate` (+ `maySubmit`), `RemoteControlGate` (copy, `params`, `answer(reply:)`, `answer(error:)`, `gate`, `needsCheck`), all stubs |
| Phone checks | same file | `RemoteControlMonitor`: per-host answers in memory, one check per host at a time, `refresh`, `appBecameActive(visibleHosts:)`, `gate(for:...)` (stub) |
| Store refusal | `apps/ios/Harness/Sync/SessionStore.swift` | `remoteControlGate` (stub: stored, unread). Closed: `sendRun`, `sendSteer`, `sendWithTransfers` and `enqueueMessage` write nothing |
| Composer (implementer) | `apps/ios/Harness/Composer/ComposerView.swift`, `apps/ios/Harness/Views/SessionView.swift` | the notice (`remote-control-off-notice`, one accessibility element), **Check again** (`remote-control-check-again`), Send disabled with the hint, the placeholder, the checks on open, after a send and on foreground; demo flags `-demo-remote-control-off` and `-demo-remote-control-off-once` |
| Copy | `apps/parity/ux-contract.json` group `remoteControlGate` | the fixed strings, which must appear as literals in the Swift source |

## The decision

`RemoteControlGate.gate` closes the composer only when all of these hold:

1. there is an answer, and it is `off(deviceAllowed: false)`;
2. it was received in this foreground period (`receivedAtMs >= activeSinceMs`),
   is younger than `staleAfterMs` (300 000 ms), and isn't from the future;
3. the phone is online; and
4. the host isn't known to be offline (presence `offline`). Presence `unknown`
   doesn't open it: the answer is itself proof the host was there.

Everything else is `.open`, today's composer with today's wording. A check
that fails replaces the earlier answer (it doesn't keep an old off). Answers
live in memory only. `needsCheck` is true when there is no fresh answer and no
check in flight.

## Plan

Layers: **rule** (pure function), **vector** (shared JSON, both runners),
**model** (`RemoteControlMonitor`, `SessionStore`, injected clock and fetch),
**engine** (Rust integration through `RelayRpc` and the real engine),
**UI** (XCUITest on the demo, not run by CI).

| Id | The person or caller | Then | Layer | Test | Fails on the base because |
|---|---|---|---|---|---|
| RC-1 | Opens a chat whose host answered off and doesn't allow this phone | The composer is closed, names the host, `maySubmit` is false; presence still `unknown` closes it too | rule | `RemoteControlGateTests.testAConfirmedOffHostClosesTheComposerAndNamesIt` | stub gate is always open, `maySubmit` always true |
| RC-2 | Reads the notice | **Remote control is off**; "To send a prompt, open Settings → Devices on Studio Mac and turn on Allow remote control."; **Check again** / **Checking…**; placeholder "Sending unavailable" | rule, vector, copy | `testTheGateReadsAsTheIssueAsks`, `ParityTests.testTheRemoteControlGateMatches`, `ParityTests.testEveryContractStringIsInTheSwiftSource` | stub copy is empty; the contract strings aren't in the source |
| RC-3 | Sends, follows up, sends an image prompt and queues while closed | No bubble, no `run`/`steer` command, no queue row, no `lastSubmittedMessageId`; the demo responder is not called | model | `testAClosedGateSendsNothingAndQueuesNothing`, `testAClosedGateKeepsTheDemoResponderQuiet` | the store ignores `remoteControlGate` |
| RC-4 | While closed, presses Stop and answers a question | Interrupt and the answer still go (the host drains them with remote control off) | model | `testAPromptAlreadyWaitingStaysWaitingWhenTheGateCloses` | the blocked `sendRun` in the same test goes through |
| RC-5 | Opens the composer with nothing known | Open, and a check is needed; none while one is in flight; none after a fresh answer | rule | `testNoAnswerYetNeedsACheckAndDoesNotBlock` | stub `needsCheck` is always false |
| RC-6 | Returns to the app | Earlier answers are stale; visible hosts are asked again, others aren't | model | `testReturningToTheAppRechecksAndDropsTheOldAnswer` | stub monitor records nothing |
| RC-7 | Taps **Check again** after turning it on | The second answer replaces the first and the composer opens | model | `testCheckAgainReopensTheComposerWhenTheHostTurnsItOn` | stub monitor records nothing |
| RC-8 | Host goes offline, or the phone does, after a confirmed off | Open, with today's offline wording | rule | `testAnOfflineHostKeepsTodaysWaitingBehaviour` | stub gate never closes, so the precondition fails |
| RC-9 | The check can't reach the host, times out, or gets an error | Open; a failed re-check lifts an earlier off | rule, model | `testAFailedOrUnreachableCheckNeverBlocks`, `testAFailedRecheckLiftsTheGate` | stub reads every error as `on`; monitor records nothing |
| RC-10 | Hasn't been answered yet | Open (see RC-5) | rule, vector | `testNoAnswerYetNeedsACheckAndDoesNotBlock`, vector case "never checked" | as RC-5 |
| RC-11 | Asks `GetRemoteControl` over the relay | `{enabled, deviceAllowed}` for an identified caller, `{enabled}` otherwise; asking parks nothing and turns nothing on; the answer matches what the host does with that device's Run (parks, then runs after Always allow); local IPC keeps `{enabled}` | engine, rule, vector | `get_remote_control_tells_a_device_whether_its_prompts_would_run`, `relay_status_says_whether_the_host_runs_an_identified_callers_prompts`, `the_remote_control_gate_vector_matches_the_host` | no `deviceAllowed` in the reply |
| RC-12 | Is a phone the host always allows | Not blocked | rule, vector | `testADeviceTheHostAlwaysAllowsIsNotBlocked` | stub gate never closes, so the contrast assertion fails |
| RC-13 | Talks to a host from before this change (`{enabled: false}` only) | Not blocked: an unknown | rule, vector | `testAnOlderHostThatDoesNotSayIsNotBlocked` | stub reads every reply as `on` |
| RC-14 | Checks | Asks `GetRemoteControl` with exactly `{relayDeviceId: <this phone>}`, with a deadline of at most 5 s | rule, vector | `testTheCheckNamesThisPhoneAndNothingElse` | stub params are empty, the method is empty, the timeout is 0 |
| RC-E1 | The setting is turned off while a draft is typed | The next check (Check again, after a send, the foreground) closes the gate; the draft stays (RC-UI-1) | model, UI | `testARefreshThatFindsItTurnedOffClosesTheGate` | stub monitor records nothing |
| RC-E2 | The setting is turned on while the gate shows | Check again and the foreground both reopen it, the draft kept | model, UI | `testCheckAgainReopensTheComposerWhenTheHostTurnsItOn`, `testReturningToTheAppRechecksAndDropsTheOldAnswer`, `RemoteControlGateUITests.testCheckAgainReopensSendingAndKeepsTheDraft` | as RC-7; no notice in the UI |
| RC-E3 | Host goes offline while the gate shows | Open, today's offline wording | rule, vector | `testAnOfflineHostKeepsTodaysWaitingBehaviour`, vector "confirmed off, then the host went offline" | as RC-8 |
| RC-E4 | Had a prompt waiting before the setting went off | It stays pending (neither dropped nor re-sent); the host keeps it for approval | model, engine | `testAPromptAlreadyWaitingStaysWaitingWhenTheGateCloses`; the host side is `remote_chat2_run_parks_until_opt_in_or_approval` (existing) | the blocked `sendRun` goes through |
| RC-E5 | Has two hosts, one off | Each host is checked and gated on its own | model | `testTwoHostsAreCheckedSeparately` | stub monitor records nothing |
| RC-E6 | Uses a chat on a cloud sandbox, or on a Windows or Linux computer | A sandbox answers `deviceAllowed: true` (never gated); another desktop with it off is gated under its own name, never "Mac" | engine, rule, vector | `a_cloud_sandbox_tells_every_device_it_runs_their_prompts`, `testTheGateNamesTheHostNotAMac` | no `deviceAllowed`; stub gate never closes |
| RC-E7 | Has an off from earlier: an older foreground period, past 5 min, a clock that went back, or a previous launch | Not trusted: open, and a check is needed; a new launch knows nothing | rule, vector, model | `testAnOldAnswerIsNeverTrusted`, `testANewLaunchStartsUnknown` | stub `staleAfterMs` is 0 and the gate never closes; monitor records nothing |
| RC-E8 | The check is slow | While in flight: open, `isChecking` true; when it answers, recorded | model | `testASlowCheckDoesNotBlock` | stub `isChecking` is always false |
| RC-E9 | Uses VoiceOver | The notice reads as one sentence; Send's hint is "Unavailable: remote control is off on Studio Mac." | rule, vector, UI | `testVoiceOverReadsTheNoticeAsOneSentenceAndTheSendHintNamesTheHost`, RC-UI-1 | stub copy is empty |
| RC-E10 | Uses the largest accessibility text size | The notice is on screen and Check again is reachable | UI | `RemoteControlGateUITests.testTheGateFitsAtTheLargestTextSize` | no notice |
| RC-E11 | Taps Check again twice quickly | The host is asked once | model | `testTwoChecksAtOnceAskTheHostOnce` | stub never asks |
| RC-E12 | Phone offline after a confirmed off | Open, today's "Phone is offline" wording | rule, vector | `testAnOfflineHostKeepsTodaysWaitingBehaviour` | as RC-8 |
| RC-E13 | Host's device row has no name | "the computer this chat runs on" | rule, vector | `testTheGateNamesTheHostNotAMac` | stub fallback is empty |
| RC-UI-1 | Opens the chat with the demo host off, types, taps the disabled Send, leaves and comes back | The notice explains; Send is disabled; no bubble; the draft stays, also after leaving and coming back | UI | `RemoteControlGateUITests.testTheGateExplainsKeepsTheDraftAndSendsNothing` | no notice |
| RC-UI-2 | With the demo host off once, types and taps Check again | The notice goes, Send is enabled, the draft is kept | UI | `RemoteControlGateUITests.testCheckAgainReopensSendingAndKeepsTheDraft` | no notice |
| RC-UI-3 | At AccessibilityXXXL | The notice fits; Check again is hittable | UI | `RemoteControlGateUITests.testTheGateFitsAtTheLargestTextSize` | no notice |
| RC-I1 | Sends an image prompt while closed (implementer) | No bytes are stashed and no escort starts | model | `testAClosedGateStashesNoImageBytes` | the stash is written before `sendRun` refuses |
| RC-I2 | Sends review comments from the diff sheet while closed (implementer) | Refused and reported (`sendReviewPrompt` is false), so the comments are kept | model | `testAReviewPromptIsRefusedWhileTheGateIsClosed` | no gate on the review path; the sheet cleared comments that never left |
| RC-I3 | The host's relay dial hangs (implementer) | The check gives up at its deadline and reads as unreachable | rule | `testTheCheckDeadlineDoesNotWaitForAHungCall` | no deadline existed |

What the host enforces doesn't change: `admit_remote_command`,
`admit_relay_caller`, `park_unapproved_remote` and their tests
(`crates/engine/tests/remote_control.rs`, `crates/rpc/src/remote_control.rs`)
stay as they are, and must still pass.

## Open questions, and the conservative answer each test pins

1. **A phone the host always allows.** The issue says to block whenever the
   host confirms remote control is off. The host runs an Always-allowed
   device's prompts with it off, so blocking would break a setup that works
   today. **Don't block it** (RC-11, RC-12). This needs the new `deviceAllowed`
   field.
2. **Hosts from before this change** don't say `deviceAllowed`. **Treat that as
   unknown and don't block** (RC-13). The gate works only once the computer is
   updated. The alternative (block on `enabled: false` alone) would break
   Always-allowed phones on older hosts.
3. **"Connect first"** is read as "check when the composer opens", not "do a
   round trip before every send". A send never waits for a check (RC-E8), and
   a check runs after each send so a setting turned off while typing shows up
   straight after (RC-E1). The prompt sent in that window parks on the host, as
   today.
4. **Offline, unreachable or failed** after a confirmed off: **open, with today's
   wording** (RC-8, RC-9, RC-E3, RC-E12). Without a current answer the phone
   can't confirm, and the issue keeps today's behaviour for an unreachable
   host.
5. **How long an off is trusted:** in memory only, within this foreground
   period, for at most 5 minutes, never from a clock that went back (RC-E7).
6. **Prompts already waiting** keep today's "Waiting for <host> to start it"
   wording and stay pending for the host's approval. They aren't re-labelled,
   cancelled or re-sent (RC-E4). Saying they await approval would be a
   separate change.
7. **Queued rows that already exist** (Send now, Edit, Remove in the queue
   panel) aren't new prompts. This change leaves them alone. Their host RPCs
   already get the host's own refusal text.
8. **The new-session screen** on a computer with remote control off is out of
   scope. The issue is about a chat's composer.
9. **`deviceAllowed` answers about the id the caller names.** Relay callers
   name themselves (`relayDeviceId`) and are signed-in devices of the same
   account. A caller could learn whether another of the account's device ids
   is Always allowed. That's one bit, with nothing admitted, but it needs a
   human reviewer's agreement (the issue is labelled `human review`).
10. **Desktop label drift.** The notice points at the desktop's Settings label
    "Allow remote control" (`apps/nano/src/view_settings_devices.zig`). The Rust
    runner pins the words against the engine's refusal text. No Zig runner
    reads the vector, so a renamed desktop label wouldn't fail a test here.

## Warnings for the implementer

- `RelayRpc::handle` strips `relayDeviceId` before calling the inner service, so
  `deviceAllowed` has to be added in `RelayRpc`, from the `approved` it already
  computes, not in `EngineRpc`'s `GET_REMOTE_CONTROL` arm. That arm also serves
  local IPC, whose reply `local_ipc_can_change_remote_control` pins as exactly
  `{ "enabled": false }`.
- `sendWithTransfers` stashes the bytes and spawns an escort before it calls
  `sendRun`. Check the gate first, or a blocked image send leaves bytes behind
  and an escort retrying forever.
- The phone has to name itself (`relayDeviceId`). Without it, a phone the host
  always allows is answered without `deviceAllowed` and is (correctly) never
  blocked, so the gate would never show for anyone.
- `-phoneSplit off` is in every UI test's launch arguments. The demo flags
  (`-demo-remote-control-off`, `-demo-remote-control-off-once`) must answer for
  the demo host `dev-mac`, which hosts `chat-tabs`.

## Commands

Rust, from the repository root, with the worktree's own target directory:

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
  -resultBundlePath $PWD/target/unit.xcresult \
  -only-testing:HarnessTests/RemoteControlGateTests -only-testing:HarnessTests/ParityTests
scripts/heavy-build.sh xcodebuild test-without-building -project apps/ios/Harness.xcodeproj -scheme Harness \
  -destination "platform=iOS Simulator,id=<udid>" -derivedDataPath $PWD/target/ios-dd \
  -resultBundlePath $PWD/target/ui.xcresult \
  -only-testing:HarnessUITests/RemoteControlGateUITests
xcrun xcresulttool get test-results summary --path target/unit.xcresult
```

## Results on the test author's commit

Every new test compiles and fails on an assertion, with no crash or hang.
Existing tests in the same runs still pass.

| Run | Command | New tests | Fail | Existing tests in the run |
|---|---|---|---|---|
| harness-rpc | `cargo test -p harness-rpc --lib remote_control` | 2 | 2: the reply has no `deviceAllowed` | 13 pass |
| harness-engine | `cargo test -p harness-engine --test remote_control` | 2 | 2: `{"enabled": false}` where `{"enabled": false, "deviceAllowed": false}` is expected, and the same for the sandbox | 15 pass |
| iOS unit | `-only-testing:HarnessTests/RemoteControlGateTests -only-testing:HarnessTests/ParityTests` | 23 (22 in `RemoteControlGateTests`, plus `testTheRemoteControlGateMatches`), and the new `remoteControlGate` contract group | 24: all 22 `RemoteControlGateTests`, `testTheRemoteControlGateMatches`, and `testEveryContractStringIsInTheSwiftSource` (the five new strings aren't in the source) | 34 `ParityTests` pass |
| iOS UI | `-only-testing:HarnessUITests/RemoteControlGateUITests` | 3 | 3: the transcript opens, then no `remote-control-off-notice` appears | none in the run |

Before the stub tests, a scratch test (not committed) confirmed the premise
behind RC-12 on this base: after `approve_remote_device`, a chat2 Run from that
device drains with remote control off.

## Results on the implementer's commit

| Run | Command | Result |
|---|---|---|
| harness-rpc | `cargo test -p harness-rpc --lib remote_control` | 15 pass (13 existing, 2 new) |
| harness-rpc, whole crate | `cargo test -p harness-rpc` | 40 + 13 pass, 1 ignored (as before) |
| harness-engine | `cargo test -p harness-engine --test remote_control` | 17 pass (15 existing, 2 new) |
| harness-engine, other relay users | `--test mcp_propose --test mcp_server_config`, `--lib rpc::` | 40, 39 and 30 pass |
| iOS unit | `-only-testing:HarnessTests/RemoteControlGateTests -only-testing:HarnessTests/ParityTests` | 61 pass (25 `RemoteControlGateTests`, 3 of them the implementer's, and 36 `ParityTests`) |
| iOS UI | `-only-testing:HarnessUITests/RemoteControlGateUITests` | 3 pass |
| iOS, every unit test | `-only-testing:HarnessTests` | 983 run, 981 pass. The two failures (`ChildSessionVisibilityTests.testChildChatsCannotBeOpenedOrPagedToFromTheAppModel`, `CloudGatewayTests.testStablePhoneDeviceNameIsLegalAndCollisionResistant`) fail the same way on `be72f02f` in the same simulator, so they predate this change |

The relay keeps the inner `GetRemoteControl` reply as it is and only adds
`deviceAllowed` for an identified caller, so the existing
`relay_rpc_refuses_queue_command_until_remote_control_is_on` (whose inner
service echoes the method) still passes unchanged.

Where the composer's gate also applies: the store refuses while it is closed,
so the two review-comment sheets (diff sheet and the Duo's Inspect) disable
Send with the reason and keep the comments, a Watch dictation to that chat is
answered with the notice's sentence instead of "delivered", Voice Mode's button
is hidden, and the full-height Write page's Send is disabled with the hint. When
the composer leaves the screen the store's gate opens again: nothing on screen
would explain a refusal, so other senders keep today's behaviour (the host
parks the prompt). The breaker changed this for the Watch and the review
sheets, which say why themselves (RC-B6 to RC-B8).

## Breaker

The breaker attacked the implementer's commit and changed the behaviour where
a test showed a defect. Each row's test fails with the fix reverted (the
"Fails without the fix" column says how; shown by reverting the fix in the
working tree, as in the mutation pass) and passes with it.

| Id | The person or caller | Then | Layer | Test | Fails without the fix because |
|---|---|---|---|---|---|
| RC-B1 | Asks, sends the app to the background before the answer, and comes back | The late answer is from before and is dropped, whichever way it went; the visible host is asked again rather than the return waiting on the old question | model | `testACheckAskedBeforeTheAppWentAwayIsNotTrustedWhenItAnswers` | the return joined the old check (one call, not two), and its answer was stamped on arrival and trusted |
| RC-B2 | As RC-B1, with that chat's composer no longer on screen | The host isn't left "checking"; the next composer for it asks; the late answer is dropped | model | `testACheckFromBeforeTheAppWentAwayDoesNotHoldItsHost` | the old answer was recorded as fresh |
| RC-B3 | Opens a composer after a check that couldn't reach the host or failed | It asks again (`checkOnOpen`) instead of trusting "open" for 5 minutes, so a host that came back with remote control off closes the gate before a prompt is sent | rule, model | `testOpeningTheComposerAsksAgainAfterACheckThatLearnedNothing` | `needsCheck` alone treats an unreachable answer as fresh (the vector's `needsCheck` stays as written; the new rule is beside it) |
| RC-B4 | The host's device name holds bidirectional controls, line breaks, control characters or 10 000 characters | The notice reads left to right on one line: bidi controls dropped, controls and breaks as one space, cut at 60 characters with "…"; right-to-left text itself kept | rule | `testAHostNameCannotTurnTheNoticeAroundOrBreakItsLine` | the name was only trimmed, so U+202E turned the rest of the sentence around |
| RC-B5 | The host answers with numbers, strings, arrays, `null` or 2 MB of padding | Never blocks, never crashes: `enabled: 0` is failed, `deviceAllowed: 0` or `"false"` is "didn't say" | rule | `testAMalformedOrHostileReplyNeverBlocks` | (passes; kills the `strictBool` mutants M14, M15) |
| RC-B6 | Dictates on the Watch to a chat whose host confirmed off, with the phone locked or another screen open | Refused on the Watch with the notice's sentence; nothing sent | model | `testTheWatchObeysTheHostsAnswerWithTheComposerOffScreen` | the Watch read the store's copy, which is open whenever that composer isn't on screen, and reported "delivered" for a prompt the host parks |
| RC-B7 | Dictates on the Watch after the off it last saw went stale (the app was in the background past 5 minutes) | Sent and reported delivered; never "delivered" while nothing was sent | model | `testTheWatchDoesNotRefuseOnAStaleClosedComposer` | the Watch refused on the composer's copy, which is never re-evaluated in the background |
| RC-B8 | Sends review comments while a question panel has replaced the composer | Refused; the sheet shows the reason and keeps the comments | model | `testAReviewWithTheComposerOffScreenObeysTheHost` | the sheet read the store's copy (open off screen), cleared the comments and the prompt parked |
| RC-B9 | Speaks a prompt in Voice Mode after the gate closed | Voice Mode stops listening and shows the notice's sentence | model | `testVoiceModeSaysWhyWhenTheChatRefusesItsPrompt` | the refusal was silent and Voice Mode waited in "processing" for ever |
| RC-B10 | Taps Resume conversation after a reconnect while the gate is closed | Nothing is sent and Resume stays offered (and isn't shown while closed; the notice says why) | model | `testAResumeTheChatRefusedIsOfferedAgain` | the one Resume was claimed before the refused send, so it was spent |
| RC-B11 | Any sender | `sendRun` and `sendSteer` say whether they sent; `ComposerGate.refusal` is the notice's sentence | model | `testEverySendSaysWhetherItWent` | they returned nothing, so callers reported success |
| RC-B12 | Taps Check again | A 44 pt hit area around the 36 pt capsule | UI | `RemoteControlGateUITests.testTheGateExplainsKeepsTheDraftAndSendsNothing` | the hit area was the 36 pt capsule |
| RC-B13 | Any device of the account asks `GetRemoteControl` naming another device id | Learns that id's Always allow and nothing else: a never-seen id answers exactly as a known unallowed one; nothing parked, approved or turned on, with remote control off or on; through the production relay stack | engine | `asking_about_any_device_id_reveals_one_bit_and_changes_nothing` | (passes; pins the disclosure for review, below) |

What changed with these: the Watch and the review sheets obey the host's fresh
answer whether or not the chat's composer is on screen (each says why), and the
store's copy is brought up to date before a Watch send so a stale copy never
refuses or drops one. The composer also hands the store its gate when it comes
back on screen. Other senders off the composer (a new chat's first prompt) are
unchanged.

### Who learns what from `deviceAllowed` (for human review)

- The caller id is **self-asserted**: `RelayRpc::handle` reads it from the
  request's params (`relayDeviceId`, then `fromDevice`, `deviceId`,
  `entry.issuedBy`). The device room stamps only a connection id (`from`) on
  a frame; nothing binds a device id to the connection.
- **Same account only.** The edge's device room (`edge/src/device-room.ts`)
  admits a client socket only when the authenticated user owns the room, and
  refuses a sandbox-tier token as a client. A compromised edge could inject
  anything, as before.
- **What is learned:** one bit per id, whether this computer Always allows it
  (or is a cloud sandbox, which answers true for everyone). An id it has never
  seen answers as a known unallowed one, so the reply can't list devices. The
  account's device ids are already in its registry, visible to its devices.
- **What asking does:** nothing. It isn't admitted, parked, approved or
  logged; `GetRemoteControl` is a probe served with remote control off.
- **Not new:** the same caller can already write a chat2 Run stamped
  `issuedBy` with an Always-allowed device's id, which runs with remote control
  off (`admit_remote_command` trusts `issuedBy`). That is a wider, older gap
  than this bit and is out of scope here.
- The breaker found no cross-account path, so left the field as it is.

### Mutation pass

Narrow runs: `cargo test -p harness-rpc --lib remote_control`, `cargo test -p
harness-engine --test remote_control`, and `xcodebuild test
-only-testing:HarnessTests/RemoteControlGateTests
-only-testing:HarnessTests/ParityTests`.

| # | Where | Mutant | Result | Killed by |
|---|---|---|---|---|
| M1 | host rule | `deviceAllowed` for any caller (no `relay_caller_identified` check) | killed | `relay_status_says_…`, `the_remote_control_gate_vector_matches_the_host` |
| M2 | host rule | `deviceAllowed` flipped | killed | same |
| M3 | host rule | `enabled` flipped | killed | same |
| M4 | host rule | the placeholder `unknown` counts as a device | killed | the two above, `unidentified_callers_are_refused_not_parked`, `allow_once_grant_…` |
| M5 | relay wiring | `deviceAllowed` from `true` instead of `approved` | killed | `get_remote_control_tells_…`, `asking_about_any_device_id_…` |
| M6 | relay wiring | the `GetRemoteControl` method check flipped | killed | `get_remote_control_tells_…`, `a_cloud_sandbox_…`, `asking_about_any_device_id_…` |
| M7 | relay wiring | `identified` instead of `approved` | killed | `get_remote_control_tells_…`, `asking_about_any_device_id_…` |
| S1 | freshness | `receivedAtMs > activeSinceMs` | killed | `testTwoHostsAreCheckedSeparately` and three more |
| S2 | freshness | `receivedAtMs < nowMs` | killed | `testTwoHostsAreCheckedSeparately`, RC-B6 |
| S3 | freshness | `<= staleAfterMs` | killed | `testAnOldAnswerIsNeverTrusted`, the vector |
| S4 | gate | `hostStatus != .offline` removed | killed | `testAnOfflineHostKeepsTodaysWaitingBehaviour`, the vector |
| S5 | reply reading | `strictBool` takes any number as a boolean | killed by RC-B5 | `testAMalformedOrHostileReplyNeverBlocks`; the implementer's tests had no numeric reply, so it would have survived them |
| S6 | send path | `sendWithTransfers` guard removed | killed | `testAClosedGateStashesNoImageBytes` |
| S7 | send path | `sendRun` guard removed | killed | RC-B9, RC-B11 |
| S8 | send path | `enqueueMessage` guard removed | killed | `testAClosedGateSendsNothingAndQueuesNothing` |
| S9 | gate | closes on any answer but `on` | killed | `testAnOlderHostThatDoesNotSayIsNotBlocked`, `testAFailedRecheckLiftsTheGate`, RC-B5 |
| S10 | gate | `phoneOnline` dropped | killed | `testAnOfflineHostKeepsTodaysWaitingBehaviour`, the vector |
| S11 | `needsCheck` | "one check at a time" dropped | killed | `testNoAnswerYetNeedsACheckAndDoesNotBlock` |
| S12 | monitor | the return doesn't move `activeSinceMs` | killed | `testReturningToTheAppRechecksAndDropsTheOldAnswer` |
| S13 | send path | `sendSteer` guard removed | killed | `testAClosedGateSendsNothingAndQueuesNothing`, RC-B11 |
| S14 | send path | a refused `sendRun` reports sent | killed | RC-B9, RC-B11 |
| S15 | Watch | the store's stale copy isn't brought up to date | killed | RC-B7 |
| S16 | review | the review ignores the fresh answer | killed | RC-B8 |
| S17 | reply reading | a reply that isn't an object reads as a confirmed off | killed | RC-B5 |
| E1 | monitor | `refresh` joins an in-flight check of an older foreground period | **survives, equivalent** | `appBecameActive` disowns every in-flight check before it asks, so no in-flight check of an older period exists when `refresh` looks; the generation check in the join is a second guard |

Tried 25, killed 24, one equivalent. Each breaker fix was also reverted on its
own: dropping the late-answer guard, keeping old in-flight checks on return,
no re-ask after unreachable, keeping bidi controls, the Watch reading the
store's copy, the review reading only the store's copy, a silent Voice Mode
refusal, and a Resume spent on refusal each fail their RC-B test.

### Results on the breaker's commit

| Run | Command | Result |
|---|---|---|
| harness-rpc | `cargo test -p harness-rpc --lib remote_control` | 15 pass |
| harness-engine | `cargo test -p harness-engine --test remote_control` | 18 pass (one new: `asking_about_any_device_id_reveals_one_bit_and_changes_nothing`) |
| iOS unit | `-only-testing:HarnessTests/RemoteControlGateTests -only-testing:HarnessTests/ParityTests` | 72 pass (36 `RemoteControlGateTests`, 11 of them the breaker's) |
| iOS UI | `-only-testing:HarnessUITests/RemoteControlGateUITests` | 3 pass |
| iOS, every unit test | `-only-testing:HarnessTests` | 994 run; the same two tests fail as on `be72f02f` (`ChildSessionVisibilityTests.testChildChatsCannotBeOpenedOrPagedToFromTheAppModel`, `CloudGatewayTests.testStablePhoneDeviceNameIsLegalAndCollisionResistant`) |

Not covered by a test: the composer handing the store its gate when it comes
back on screen (`onAppear`), and the Voice Mode and Resume view wiring beyond
`VoicePrompt.send` and `ReauthOutcomes.resume`, which the tests call.
