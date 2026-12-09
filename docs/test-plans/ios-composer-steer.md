# Test plan: the iPhone composer's Steer steers, and a closed editor's lease release is confirmed (#432, #438)

## #432: Steer only queued

During a running turn the composer shows a **Steer / Queue** chip
(`ComposerSteerChip`, `apps/ios/Harness/Views/NewSessionView.swift`). Choosing
Steer only changes `holdForTurnEnd` on the row `deliver` writes
(`ComposerView.swift` `deliver`, `store.enqueueMessage(..., holdForTurnEnd:
!effectiveSteersNow)`). The host never reads that flag: `drain_queue`
(`crates/engine/src/doc_host.rs`) holds every row while a turn is in flight
(`if sessions.turn_in_flight(..) { return; }`) and sends the head as the next
turn once it ends. So a "steered" message waits exactly like a queued one, and
the send button announces **Queue message** in both modes.

#449 added a real steer for queue rows: `QueueAction.steer` →
`SteerQueuedMessageNow`, offered when `MessageQueue.canSteer(row,
supportsActions:supportsSteering:pending:)` holds (text-only, no gate, the queue
relay host advertises `message-queue-actions-v1`, and its live catalog says the
agent steers at a step boundary). The desktop's composer Steer does the same:
it queues the message, then calls `STEER_QUEUED_MESSAGE_NOW` with the row's id
(`apps/nano/src/app_queue.zig` `steer` / `onQueuedSteer`).

**The fix:** the composer decides its delivery with one pure rule that reuses
`MessageQueue.canSteer` on the draft as if it were a row. When it says
`.steer`, the composer enqueues the row (unheld) and calls
`store.steerComposerRow(id:)`, which sends `QueueAction.steer` for that row and
reads the host's answer. When it can't steer (attachments, an outdated or
offline host, an agent that doesn't steer), the chip and the send button say
**Queue**, and a notice says the message will wait. Nothing on this path sends
`SendQueuedMessageNow` or an interrupt.

**No engine change.** `steer_queued_now` already does everything the phone
needs: it never interrupts; it refuses an agent that can't steer, a row with
attachments or a gated row and leaves the row queued; and if the turn ended
before it ran, it starts the row as the next turn with the same id. Existing
engine tests pin each of these (rows CS-E1 … CS-E4).

## #438: a failed lease release is ignored

The queued Attachments editor takes a protected-edit lease
(`BeginQueuedMessageEdit`). Closing it without saving calls
`releaseAttachmentLease`, which drops the lease locally and fires
`FinishQueuedMessageEdit(cancel)` in a detached task, ignoring the result. If
the host is unreachable, the row stays gated for this phone, expires after 60 s
into `ReviewRequired`, and nothing on the phone said so. Reopening the editor
asks for a new lease, which the host refuses as `Locked` while the old one
lives, so the phone says "being edited on another device".

**The fix:** the release result goes through `MessageQueue.leaseRelease`, and a
`QueueLeaseReleaseState` keeps an unconfirmed lease: the composer shows its
notice with **Retry release**, the row says **Release not confirmed** while the
host still holds it for this phone, reopening the editor reuses the held lease,
and the state follows the host's projection (a row the host freed, removed or
gave to another device drops it). The host's cancel accepts the lease id also
after expiry into review (`finish_queued_message_edit` matches
`ReviewRequired.previous_lease_id`), so Retry clears a review too.

## Prior work

- #449 (merged, fixes #444): row-level Steer and Stop and send, `canSteer`,
  `QueueAction.steer`, the capability checks keyed on the queue relay host.
  Reused, not changed.
- #95 (closed): desktop capability fallback; not this control.
- No open or merged PR covers #432 or #438 (searched 2026-12-10).

## Stub API (the implementer fills these in)

`apps/ios/Harness/Models/MessageQueue.swift`:

```swift
enum ComposerDeliveryAction: String { case send, steer, queue }
enum ComposerSteerBlock: String { case attachments, hostOutdated, hostOffline, agent }
struct ComposerDelivery: Equatable {
    var action: ComposerDeliveryAction
    var steerBlock: ComposerSteerBlock?
    var chipLabel: String            // "Steer" | "Queue"
    var accessibilityLabel: String   // send button: "Send message" | "Steer message" | "Queue message"
    var notice: String?
}
enum ComposerSteerOutcome: String { case steered, delivered, keptQueued }
extension MessageQueue {
    static func composerDelivery(turnRunning:hasAttachments:hostSupportsActions:hostOnline:agentSteers:holdForTurnEnd:) -> ComposerDelivery
    static func composerSteerOutcome(acknowledged: Bool?, rowStillQueued: Bool) -> ComposerSteerOutcome
    static func composerSteerNotice(_: ComposerSteerOutcome) -> String?
    static func leaseRelease(_: QueueEditFinishResult) -> QueueLeaseReleaseOutcome
    static func rowStatus(_: QueuedMessage, editingHere:pending:releaseUnconfirmed:) -> String?
}
enum QueueLeaseRow: String { case released, held, gone, hostDecides }
struct QueueLeaseReleaseOutcome: Equatable { var row; var notice: String?; var offersRetry: Bool }
struct QueueLeaseReleaseState {
    private(set) var lease: QueueEditLease?; private(set) var notice: String?; var offersRetry: Bool
    mutating func record(_: QueueEditFinishResult, releasing: QueueEditLease)
    func lease(toReopen rowId: String) -> QueueEditLease?
    func releaseUnconfirmed(for rowId: String) -> Bool
    mutating func reconcile(with queue: [QueuedMessage], ownDeviceId: String)
}
```

`apps/ios/Harness/Sync/ComposerSteer.swift`:
`SessionStore.steerComposerRow(id:call:) async -> ComposerSteerOutcome?`: nil
when nothing was asked (row missing, a row `QueueAction.steer.canApply`
refuses, or a steer for it already pending); otherwise one
`SteerQueuedMessageNow` and the outcome, with `queueActionError` set to the
outcome's notice (nil for `.steered` and `.delivered`).

## The rules

- `steerPossible = !holdForTurnEnd && MessageQueue.canSteer(draftRow,
  supportsActions: hostSupportsActions, supportsSteering: hostOnline &&
  agentSteers, pending: false)`, where `draftRow` carries the draft's
  attachments. `chipLabel` is "Steer" exactly when `steerPossible`, turn or not.
- No turn running: `.send`, "Send message", no notice, no block.
- A turn running: `.steer` / "Steer message" when `steerPossible`, else
  `.queue` / "Queue message". A notice and a block only when Steer was chosen
  (`!holdForTurnEnd`) and the message waits. Reasons in order: attachments,
  host outdated, host offline, agent.
- `agentSteers` is the live catalog's `midTurnSteering` for the chat's harness
  on the queue relay host. Today `queueSteeringTarget` only asks while the queue
  is non-empty; the composer needs the answer with an empty queue too.
- Host answer: acknowledged → `.steered`; otherwise `.delivered` if the row has
  left this phone's queue, `.keptQueued` if it is still there.

## Copy (in `apps/parity/ux-contract.json`; the table cases in `vectors/message-queue.json`)

| Where | Text |
|---|---|
| Send button, steering | Steer message |
| Notice, attachments | Steer takes text only, so this message will wait for the turn to end. |
| Notice, outdated host | Update the chat host to steer. This message will wait for the turn to end. |
| Notice, offline host | The chat host is offline, so this message will wait for the turn to end. |
| Notice, agent | This agent can’t take a message mid-turn, so this one will wait for the turn to end. |
| Notice, steer refused or unreachable | The host didn’t take the steer. Your message is queued for when the turn ends. |
| Notice, release unconfirmed | The chat host didn’t confirm it let the queued message go. Retry, or it will need review before it sends. |
| Notice, release refused | The chat host didn’t release the queued message. Retry, or review it in the queue. |
| Notice, lease lost | Edit protection changed on the chat host. Check the message in the queue. |
| Notice, row gone | That queued message is no longer available. (existing) |
| Button | Retry release |
| Queue row | Release not confirmed |

## Cases

Layers: **rule** = pure function, `HarnessTests`; **vector** = the shared table
through `ParityTests`; **store** = `SessionStore` with a stand-in relay
(`call:`); **UI** = `HarnessUITests` on demo data; **engine** = existing Rust
tests in `crates/engine/tests/message_queue.rs`.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CS-1 | Types text during a turn; host and agent can steer; Steer chosen | `.steer`; chip "Steer"; button "Steer message"; no notice | rule | `ComposerSteerTests.testTextOnACapableHostAndAgentSteersIntoTheRunningTurn` |
| CS-2 | Same, with an image staged | `.queue`, block `attachments`, chip "Queue", "Queue message", attachments notice | rule | `testEachBlockedSteerWaitsAndSaysWhy` |
| CS-3 | Same, host without `message-queue-actions-v1` | `.queue`, `hostOutdated`, its notice | rule | `testEachBlockedSteerWaitsAndSaysWhy` |
| CS-4 | Same, host offline | `.queue`, `hostOffline`, its notice | rule | `testEachBlockedSteerWaitsAndSaysWhy` |
| CS-5 | Same, agent without step-boundary steering | `.queue`, `agent`, its notice | rule | `testEachBlockedSteerWaitsAndSaysWhy` |
| CS-6 | Sends with no turn running (all 32 other inputs) | `.send`, "Send message", no notice | rule | `testNoTurnRunningSendsNormallyWhateverTheChoice` |
| CS-7 | Chooses Queue during a turn (all inputs) | `.queue`, "Queue", "Queue message", no notice | rule | `testQueueChosenWaitsWithoutANotice` |
| CS-8 | Any of the 64 inputs | Steers exactly when #449's `canSteer` would on the draft as a row | rule | `testTheComposerSteersExactlyWhenTheQueueRowRuleDoes` |
| CS-9 | Any of the 64 inputs | Chip, accessibility label and action name the same thing; a notice exactly when a chosen Steer waits | rule | `testTheLabelAndAccessibilityLabelAlwaysNameTheAction` |
| CS-10 | Host answers sent / not sent / error, row there or gone | steered / keptQueued / delivered; notice only for keptQueued | rule | `testTheHostsAnswerReadsAsSteeredDeliveredOrKeptQueued` |
| CS-11 | Steers a just-queued text row; host accepts | One `SteerQueuedMessageNow {chatId, id}`; `.steered`; no error | store | `testComposerSteerAsksTheHostToSteerTheQueuedRow` |
| CS-12 | Host answers `sent: false`, row still queued | `.keptQueued`; row stays; refused notice; never `SendQueuedMessageNow` | store | `testARefusedSteerStaysQueuedSaysSoAndNeverStopsTheTurn` |
| CS-13 | Host errors (agent can't steer) | `.keptQueued`; row stays; refused notice | store | `testAHostErrorKeepsTheMessageQueuedAndSaysSo` |
| CS-14 | Host unreachable at the call | `.keptQueued`; row stays; refused notice; nothing pending | store | `testAnUnreachableHostKeepsTheMessageQueuedAndSaysSo` |
| CS-15 | Turn ends between tap and steer; the host's drain already sent the row | `.delivered`; no error | store | `testATurnThatEndedFirstDeliversTheMessageWithoutAnError` |
| CS-16 | Taps again while the steer is on its way | Second call asks nothing (nil); one RPC in all | store | `testASecondTapWhileTheSteerIsOnItsWayAsksNothingMore` |
| CS-17 | Steer for a missing row or a row with attachments | nil; the host is never called | store | `testRowsThatCannotSteerAreNeverSentToTheHost` |
| CS-18 | Steers a just-queued row that hasn't reached the host yet (`sent: false`), and the host takes it on a retry | Asked again; `.steered`; only `SteerQueuedMessageNow` | store | `ComposerSteerRaceTests.testASteerThatBeatsItsRowToTheHostIsAskedAgain` |
| CS-19 | The host keeps answering `sent: false`, or the row leaves the queue between asks | Stops after its retries (`.keptQueued`, refused notice), or at once when the row is gone (`.delivered`) | store | `testItStopsAskingWhenTheTriesRunOutOrTheRowLeaves` |
| CS-20 | The host answers the steer with an error | Not retried; `.keptQueued`; nothing pending | store | `testAnErrorIsNotRetried` |
| CS-P1 | The `composerDelivery` table (13 cases, reason order included) | Matches the vector | vector | `ParityTests.testComposerDeliveryMatchesTheVector` |
| CS-P2 | The `composerSteerOutcome` table | Matches the vector | vector | `ParityTests.testComposerSteerOutcomeMatchesTheVector` |
| CS-P3 | New copy | Every contract string is a literal in the SwiftUI sources | vector | `ParityTests.testEveryContractStringIsInTheSwiftSource` |
| CS-UI-1 | Demo turn on a steering host; types text; chip on Steer, then Queue | Send button reads "Steer message", then "Queue message"; no notice for Queue | UI | `ComposerSteerUITests.testTheSendButtonSaysSteerOnlyWhenItSteers` |
| CS-E1 | Engine: steer a row whose turn already ended | Starts it as the next turn with the same id | engine | `steer_now_starts_the_next_turn_when_the_previous_turn_is_already_idle` |
| CS-E2 | Engine: steer with an agent that can't | Error; row stays; turn untouched | engine | `steer_now_leaves_the_row_when_the_agent_cannot_steer_mid_turn` |
| CS-E3 | Engine: steer a row with attachments | Error; row and turn untouched | engine | `steer_now_rejects_an_attachment_row_without_affecting_the_turn` |
| CS-E4 | Engine: an unheld text row during a steerable turn | Waits for the turn to end (the drain never steers) | engine | `queued_text_waits_for_a_steerable_turn_even_with_legacy_policy` |
| LR-1 | Closes the editor; host confirms the cancel | Row released; no notice; no retry | rule | `QueueLeaseReleaseTests.testAConfirmedReleaseFreesTheRowQuietly` |
| LR-2 | Closes the editor; host unreachable | Row held; unconfirmed notice; Retry offered | rule | `testAnUnreachableHostLeavesTheRowHeldSaysSoAndOffersRetry` |
| LR-3 | Host answers but refuses (`conflict`) | Row held; refused notice; Retry offered | rule | `testARefusedReleaseLeavesTheRowHeldSaysSoAndOffersRetry` |
| LR-4 | Host says the lease is lost | Host decides the row; lost notice; no retry | rule | `testALostLeaseLeavesTheRowToTheHostWithoutRetry` |
| LR-5 | Host says the row is missing | Gone; "no longer available"; no retry | rule | `testAMissingRowIsGoneWithoutRetry` |
| LR-6 | Unreachable, retries while still unreachable, retries again and the host confirms | Lease and notice kept until confirmed, then cleared | rule | `testARetriedReleaseKeepsItsLeaseUntilTheHostConfirms` |
| LR-7 | Refused, then lost | Retryable, then let go with the lost notice | rule | `testARefusedReleaseIsRetryableAndALostOneIsNot` |
| LR-8 | Reopens Attachments on the row after a failed release | Reuses the held lease; another row begins its own; not after release or loss | rule | `testTheEditorReopensOnTheLeaseItCouldNotRelease` |
| LR-9 | The host's projection changes after a failed release | Kept while editing or review for this phone; dropped when free, removed, or another device's | rule | `testTheKeptLeaseFollowsTheHostsProjection` |
| LR-10 | Looks at the row | "Release not confirmed" while the host holds it for this phone; host's own states otherwise; a free row shows its text | rule | `testTheRowSaysWhatTheHostHolds` |
| LR-P1 | The `leaseRelease` table, one row per finish result | Matches the vector | vector | `ParityTests.testLeaseReleaseMatchesTheVector` |
| LR-UI-1 | Demo (`-demo-queue-release-fails`): opens Attachments on row 2, closes unchanged | Unconfirmed notice, **Retry release**, row reads "Release not confirmed" | UI | `ComposerSteerUITests.testAnUnconfirmedReleaseIsShownCanBeReopenedAndRetried` |
| LR-UI-2 | Reopens Attachments on that row | Editor opens on the held lease, no "another device" error; closing again is still unconfirmed | UI | same |
| LR-UI-3 | Taps **Retry release**; host confirms | Notice and Retry gone; row shows its text | UI | same |

## Demo hooks the implementer adds

- `-demo-queue-steering` already runs a turn on a capable host. CS-UI-1 needs
  the chip and the send button to follow `composerDelivery` there.
- `-demo-queue-release-fails` (new, `DemoDataset` / `ComposerView`): the demo
  Attachments editor holds a demo lease and the local row shows the host's
  `.editing` gate for this phone; each release on close answers `.unavailable`;
  **Retry release** answers `.finished` and clears the gate.

## Implementer's notes

- **The steer can beat its row to the host.** The phone writes the row into
  the doc (it reaches the host through the chat room) and sends the steer over
  the relay; the host answers `sent: false` for a row it hasn't read yet. The
  composer calls `SessionStore.steerJustQueuedRow`, which asks again after
  0.3 s, 0.7 s and 1.5 s while the row is still queued and ungated here, then
  reads the last answer through `steerComposerRow` as before (CS-18 … CS-20).
  An error is never retried. `steerComposerRow` itself still asks once.
- **The agent's answer is cached per chat, host and agent**
  (`ComposerQueueMemory.agentSteers`) and asked once each time a turn starts
  on a host that advertises queue actions, so the composer knows it before
  anything is queued, with no call per keystroke. The queue rows' Steer reads
  the same answer.
- **The kept lease outlives the composer view** (`ComposerQueueMemory.leaseReleases`,
  per chat): closing the chat closes the editor, and the release's answer
  still lands where the chat's composer finds it when it comes back.
- Reopening the editor takes the kept lease out of the state (`take`) and
  renews it once; its close or save then answers for it. Attachments stays
  enabled on the row only while the host shows the `.editing` gate for this
  phone and the lease is kept; after expiry into review the row reads
  "Needs review" and Attachments is off, but Retry release stays.
- A notice with nothing to retry (lease lost, row gone) clears on the next
  send or Attachments edit (`clearNotice`).

## Not covered, and why

- Steering a real agent end to end from the phone (relay + host + agent):
  covered piecewise by the store tests (the phone's half) and CS-E1 … CS-E4
  (the host's half).
- The UI for an incapable host or agent during a turn: no demo switch for it;
  CS-2 … CS-5, CS-9 and CS-P1 pin the rule the view reads.
- Android: `ParityTest.kt` is named in the vectors' comments but there is no
  Android app in this repository, so the iOS runner is the only one.
