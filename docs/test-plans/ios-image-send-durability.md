# Test plan: an image prompt from the iPhone survives a full disk and a relaunch

Issues #430 and #435. Both concern the local copy of an image the phone keeps
so a queued prompt can be retried (`UploadStash`), and the pending bubble and
Retry that stand for the prompt until the host takes it (`pendingSends`).

## What main does (checked at `f8c356c0`)

| # | Claim | Held? | Evidence |
|---|---|---|---|
| 1 | A failed stash write is ignored | Yes | `UploadStash.save` wraps the write in `try?` and returns nothing (`apps/ios/Harness/Sync/UploadStash.swift`). |
| 2 | The prompt is queued and the draft cleared anyway | Yes | `SessionStore.sendWithTransfers` saves, then calls `sendRun`/`sendSteer` and `spawnEscort` unconditionally; `ComposerView` (`attachments = []`, `clearDraft`) and `NewSessionView` (`draft = ""`) clear after it returns. |
| 3 | Missing bytes at relaunch are skipped silently | Yes | `respawnEscorts(from:)` `continue`s past a ref whose `UploadStash.load` is nil; nothing is shown. |
| 4 | Pending bubbles live only in memory | Yes | `pendingSends` is written by `sendRun`/`sendSteer` only; `start()` restores the doc and respawns escorts but never rebuilds `pendingSends`, so the bubble and the status strip's Retry (`AppModel.sendState`, `SessionView.statusStrip`) vanish after a relaunch. |
| 5 | The stash only grows | Yes | Bytes are deleted only after a successful upload. `UploadStash.sweep` exists but nothing calls it, so a send that never uploads (host gone, chat deleted) keeps its bytes forever. |
| 6 | The desktop shares this rule | No | The desktop is the host: it receives `pending://` uploads (`crates/engine/src/uploads.rs`) and only parses refs for display (`apps/nano/src/attachment_refs.zig`, already pinned by `apps/parity/vectors/attachment-refs.json`). The stash, the manifest and the rebuild are phone-only, so no shared vector is added. |

## Rules

Pure functions in `apps/ios/Harness/Sync/PendingImageSends.swift`, I/O in
`UploadStash`:

- `PendingImageSends.decision(for: StashOutcome) -> ImageSendDecision`:
  queue or not, clear the draft or not, and the notice.
- `PendingImageSends.failureReason(Error) -> StashFailureReason`: a full disk
  (`ENOSPC`, `NSFileWriteOutOfSpaceError`, also as an underlying error) or
  anything else.
- `UploadStash.stage(_:chatId:messageId:) -> StashOutcome`: write every
  image's bytes (`<uploadId>.bin`) and manifest (`<uploadId>.json`) before the
  command; on the first failure remove what this send wrote and stop.
- `UploadStash.list() -> [StashEntry]`: the stash folder as entries (bytes
  length, manifest if it decodes, modification time).
- `PendingImageSends.rebuild(commands:landed:deviceId:now:stash:) -> [PendingSend]`:
  this device's unconfirmed `run`/`steer` sends from the chat's ledger, one
  per message id, oldest first, with the names of images whose bytes are gone.
- `PendingImageSends.missingNotice(_:) -> PendingSendNotice?`: what a send
  with missing images says; never Retry.
- `PendingImageSends.stashToDelete(chatId:...)`, `stashToDelete(forRemovedChat:stash:)`,
  `sweepable(stash:now:)`: what may be deleted.

### Stored metadata and its version

`<uploadId>.json` beside the unchanged `<uploadId>.bin`:
`{"v":1,"chatId":…,"messageId":…,"name":…,"bytes":N}`. The ledger in the doc
stays the source of truth for which sends exist; the manifest adds the chat
(for deleting a chat's bytes and for orphans) and the expected length (a
truncated file is not trusted).

- An older build (no manifests) reads `<id>.bin` as before; it ignores
  `.json`, and its age-based `sweep` would delete one harmlessly.
- A newer build reading an older build's stash sees bytes with no manifest:
  usable for any send the ledger names, aged out after the command TTL as
  before.
- A manifest from a newer build (higher `v`, extra keys) still reads the keys
  this build knows. Anything unreadable is treated as no manifest, never a crash.

### Constants

- `commandDefaultTtlMs` (24 h, existing): a command's life.
- `PendingImageSends.keepFailedMs` (7 days, new): how long a send that can no
  longer run keeps its bubble, its Retry and its bytes after its latest
  attempt. See open questions.

## Plan

Layers: rule (pure function), disk (the stash folder in a temporary
`DocDisk.directoryOverride`), store (a `SessionStore` started on that folder;
a relaunch is a second store for the same chat starting from what the first
left on disk). Rule tests: `apps/ios/HarnessTests/ImageSendDurabilityTests.swift`;
disk and store tests: `ImageSendDurabilityStoreTests.swift`. Synthetic ids,
names and eight made-up PNG header bytes; a fixed clock in the rules.

### Saving before queueing (#430)

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IS-1 | Sends an image prompt; every image saves | Queued, draft cleared, no notice | rule | `testSavedImagesQueueTheSendAndClearTheDraft` (guard) |
| IS-2 | Sends with the disk full | Nothing queued, no bubble, no ledger row, no files left; the draft stays; "Couldn't save synthetic photo.png on this iPhone to send it: storage is full. Free up space, then send again." | rule, store | `testOutOfSpaceKeepsTheDraftAndSaysWhichImageAndWhy`, `testAFullDiskQueuesNothingAndKeepsTheDraft` |
| IS-3 | Sends when the stash folder can't be made (a file sits where it goes, a real write failure) | As IS-2 with "…: the app couldn't write to its storage. Send again."; non-ASCII names shown as typed | rule, store | `testAnUnwritableStashKeepsTheDraftAndSaysWhy`, `testAStashFolderThatCannotBeMadeQueuesNothing` |
| IS-4 | Sends three images while the agent is busy (steer); the second fails | Nothing queued; the first's files removed again, the third never written; the notice names the second | store | `testASecondImageThatFailsLeavesNothingBehind` |
| IS-5 | — | `ENOSPC`, `NSFileWriteOutOfSpaceError` (also as `NSUnderlyingErrorKey`) read as a full disk; permission, missing file, `ENOTDIR`, others read as unwritable | rule | `testWriteErrorsAreClassifiedByCause` |
| IS-7 | Sends; save works but the host can't be reached | Queued with its bubble; bytes stay for the escort and Retry; the draft clears | store | `testASavedSendThatCannotReachTheHostKeepsItsBytesAndBubble` (guard) |
| IS-8 | Stages one image | `<id>.bin` holds the exact bytes (what `load` and an older build read) and `<id>.json` the v1 manifest; the listing returns it | disk | `testStagingWritesBytesWhereOlderBuildsReadThemAndAManifest` |

### Rebuilding the bubble and Retry after a relaunch (#435)

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IS-10 | Sends an image prompt, the app relaunches, bytes present | The bubble is back: same message id, same text, its send time, nothing missing; bytes still there | rule, store | `testAPendingImageSendIsRebuiltWithItsBytesPresent`, `testARelaunchRebuildsTheSentImagePrompt` |
| IS-11 | Relaunch, the image's bytes gone | The bubble is back and names the image; its notice: "synthetic.png is no longer on this iPhone, so it can't be sent. Attach it again in a new message."; no Retry. Two: "2 images are no longer…" | rule, store | `testAPendingImageSendWhoseBytesAreGoneSaysWhichImage`, `testMissingImagesSayWhatIsGoneAndOfferNoRetry`, `testARelaunchNamesTheImageWhoseBytesAreGone` |
| IS-12 | Relaunch, some images present, some gone | Only the gone ones are named; an older build's entry (bytes, no manifest) counts as present | rule, store | `testOnlyTheMissingImagesOfSeveralAreNamed`, `testAnOlderBuildsStashEntryCountsAsPresent`, `testARelaunchNamesTheImageWhoseBytesAreGone` |
| IS-13 | Relaunch after the host took the prompt (its message landed; or the host applied it and the message hasn't synced; or one of several attempts was applied) | No bubble, nothing undeliverable, Retry sends nothing, the bytes are freed; a send it has not taken still comes back | rule, store | `testAPromptTheHostAcceptedIsNotRebuilt`, `testARelaunchAfterTheHostTookThePromptShowsNothingAndFreesTheBytes` |
| IS-14 | Two pending sends in one chat | Both back, oldest first; another device's sends and non-prompt commands (interrupt, answers) are not | rule, store | `testTwoPendingSendsInOneChatComeBackOldestFirst`, `testEachChatRebuildsOnlyItsOwnPendingSends` |
| IS-15 | Pending sends in two chats; the stash holds both | Each chat rebuilds only its own | store | `testEachChatRebuildsOnlyItsOwnPendingSends` |
| IS-16 | Relaunch after the send expired (host never took it), bytes present | Back, and the chat reads Not delivered with Retry; Retry re-issues it | rule, store | `testASendThatCanNoLongerRunComesBackForRetry`, `testAnExpiredImageSendComesBackWithRetryAndRetryingTwiceSendsOnce` |
| IS-17 | The host rejected it; or it has no status; or a status this build doesn't know | Back. One the phone cancelled or the host superseded is not | rule | `testASendThatCanNoLongerRunComesBackForRetry` |
| IS-18 | A failed send whose latest attempt is older than a week | Not rebuilt (at exactly a week it still is) | rule | `testAFailedSendIsKeptForAWeekAfterItsLastAttempt` |
| IS-19 | A send Retry already re-issued | One bubble, shown at the first send time, grace from the latest attempt | rule | `testAReissuedSendIsOneBubbleFromItsFirstSendTime` |
| IS-20 | A text-only send, or a steer with images, waiting at relaunch | Back; a steer's images are read from its prompt's trailer | rule | `testATextOnlySendComesBackToo`, `testASteersImagesAreReadFromItsPrompt` |
| IS-21 | Taps Retry on an expired send whose image is gone | Nothing re-issued: it could never carry its image | store | `testRetryDoesNotResendASendWhoseImagesAreGone` |
| IS-22 | Taps Retry twice on an expired image send | One fresh attempt, never two | store | `testAnExpiredImageSendComesBackWithRetryAndRetryingTwiceSendsOnce` |
| IS-46 | The ledger holds malformed rows (not a map, no payload, no message id, no issuer, wrong types) | Skipped, no crash; good rows still rebuilt | rule | `testMalformedLedgerRowsAreSkipped` |

### The stash is freed, so it doesn't grow forever

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IS-30 | The host writes the prompt's message while the chat is open | Bubble gone and its bytes deleted, without a relaunch | store | `testConfirmationFreesTheStashWithoutARelaunch` |
| IS-31 | — | A chat frees: landed sends' bytes (an older build's entry too), applied sends', cancelled ones', failed ones past the week, and its own unreferenced entries older than the TTL | rule | `testAChatFreesTheBytesOfSendsTheHostHasAndKeepsTheRest` |
| IS-32 | — | It keeps: waiting sends', failed sends' within the week, its own unreferenced entries younger than the TTL (the command may still be on its way to the ledger) | rule | same |
| IS-33 | — | It never frees another chat's entries, nor an entry with no manifest that no command of its own names | rule | same |
| IS-35 | Deletes a chat / archives a chat | Deleting frees only that chat's entries; archiving frees nothing, and the archived chat's send comes back when opened | rule | `testDeletingAChatFreesOnlyItsOwnBytes`, `testAnArchivedChatsPendingSendKeepsItsBytes` |
| IS-36 | The app launches | The sweep deletes older builds' entries past the TTL, and entries with a manifest past a week plus the TTL; nothing younger | rule | `testTheLaunchSweepAgesOutOnlyWhatNoSendCanUse` |

### Storage format

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IS-40 | Writes a manifest | Round-trips; a JSON object with `v`, `chatId`, `messageId`, `name`, `bytes` | rule | `testAManifestRoundTrips` |
| IS-41 | Reads a newer build's manifest (`v` 2, extra keys) | Reads the known keys | rule | `testANewerBuildsManifestStillReads` |
| IS-42 | Reads an unreadable manifest (empty, not JSON, array, missing or mistyped keys, empty ids, `v` 0, negative length, invalid UTF-8) | No manifest; no crash | rule | `testAnUnreadableManifestReadsAsNone` |
| IS-43 | Lists a folder holding an older build's bytes alone, bytes with manifest, a manifest alone, bytes with a broken manifest, `.DS_Store`, a `.txt`, a `.bin.tmp`, a folder named `x.bin` | Four entries with the right lengths and manifests; the rest ignored | disk | `testTheListingReadsEveryBuildsFilesAndIgnoresTheRest` |
| IS-44 | A bytes file shorter than its manifest says | Counted as missing | rule | `testOnlyTheMissingImagesOfSeveralAreNamed` |
| IS-45 | A newer build stages, an older build reads | Bytes at `<id>.bin`, unchanged | disk | `testStagingWritesBytesWhereOlderBuildsReadThemAndAManifest` |

## Not covered by these tests, and why

- The composer obeying `ImageSendDecision.clearDraft` and showing `notice`
  (`ComposerView.send`, `NewSessionView`): view code with no unit seam, and
  the demo store (UI tests) never stashes. The implementer wires it; the
  breaker checks it by mutation (clear the draft regardless) and should add a
  UI or view-model test if a seam is pulled out.
- Where the missing-image notice appears (the status strip or the bubble) and
  that the strip shows no Retry for such a send: `SessionView.statusStrip`
  reads `AppModel.sendState`, which has no notion of missing images yet.
- Calling `stashToDelete(forRemovedChat:)` on delete (`AppModel.delete`, and a
  chat that disappears from the registry), and `sweepable` at launch: wiring.
- Screenshots: nothing is drawn yet; the implementer's PR needs Before/After of
  the composer notice and the rebuilt bubble.
