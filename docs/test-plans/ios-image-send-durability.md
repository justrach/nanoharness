# iOS image-send durability (#430, #435)

| ID | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IS-1 | Sends two images; the second stash destination cannot be written | No command or pending bubble is created. Only the first image staged for this attempt is rolled back; existing files are intact. | Store + disk | `testSecondAttachmentWriteFailureDoesNotPublishCommandOrRemoveOtherBytes` |
| IS-2 | Reopens a saved document with two attempts for one image, a landed message, and another phone's send | The pending bubble for this device's unresolved message is restored exactly once. | Store + disk | `testRestoredPendingImageSendOnlyShowsOwnUnadoptedMessageOnce` |
| IS-3 | Reopens a saved document after a send expired, with the image still on disk, and taps Retry | The expired message is shown as undeliverable. Retry adds a single new attempt, not a second bubble. | Store + disk | `testRestoredExpiredImageSendCanRetryUsingSavedBytes` |
| IS-4 | Reopens an expired image send with no saved bytes and no upload acknowledgement, then retries | The message remains visible. A retry never republishes the broken reference; recovery requires the file. | Store + disk | `testRestoredMissingImageDoesNotRetryWithTheSameBrokenReference` |
| IS-5 | Reopens an expired send that has no local image but does have a host upload receipt | Recovery requires a new image until the matching host is selected; Retry then reuses the committed ref and keeps the same bubble. | Store + disk | `testRetryUsesCommitReceiptOnlyForItsHost` |
| IS-6 | Replaces a missing image and repeats the recovery action | Only one new command uses the replacement, with the same message ID and prompt text. A wrong image count queues nothing. | Store + disk | `testReplacementKeepsThePromptAndCannotBeSubmittedTwice` |
| IS-7 | Retries after the host echo is in the document but before the transcript has projected it | Retry queues nothing and the host echo replaces the pending bubble. | Store + disk | `testRetryDoesNotRaceAnEchoAlreadyInTheDocument` |
| IS-8 | A live image command is rejected after reopening the session | The existing bubble stays and the ledger status change makes Reattach available. | Store + disk | `testRestoredLiveImageShowsRecoveryAfterLedgerRejection` |
| IS-9 | Taps Retry on a restored image while the saved ledger also contains an unrelated expired text command | A new attempt is queued only for the visible image message. Hidden history is not resent. | Store + disk | `testRetryRestoredImageDoesNotResendAnInvisibleTextCommand` |
| IS-10 | Retries with a receipt from the right host and upload ID but for a different filename | Reattach is offered for the original ref; no broken replay is queued. | Store + disk | `testRetryCannotUseReceiptForDifferentFileOnSameHost` |
| IS-11 | Reattaches one lost image from a two-image send; replacement staging first collides with existing bytes | The failure says the message was not resent and Reattach remains available. A fresh replacement preserves the committed image, its position, and the original Unicode prompt byte-for-byte. | Store + disk | `testPartialReattachmentKeepsGoodImageAndRecoversAfterStagingRefusal` |
| IS-UI-1 | Opens a synthetic transcript with a missing image send | The original text is visible and the status strip offers one 44-point Reattach action, not Retry. | iOS UI | `ImageRecoveryUITests.testMissingImageShowsReattachInsteadOfRetry` |

Fixtures use a temporary stash, synthetic commands and no live relay. The adopted-message check uses its stable message ID, the same key the host uses to replace the local echo.

## Local evidence

- Before (`34a1310b`, `ImageBefore.xcresult`): IS-1 through IS-4 all failed; their assertions are unchanged.
- After (`ImageAfter.xcresult`, isolated iPhone 17 / iOS 27.2): 105 passed, 0 failed, 0 skipped. This covers `SessionStoreDurabilityTests` (29), `NetworkReliabilityTests` (29), `RemoteControlGateTests` (36), `DocLockMainActorTests` (7), `ImageRecoveryUITests` (1), and `RemoteControlGateUITests` (3).
- Repeat (`ImageRepeat.xcresult`): IS-1 through IS-8 passed 20 iterations each (160 executions; no failures).
- Retry scope before (`2f665c96`, `ImageRetryScopeBefore.xcresult`): IS-9 failed because Retry also appended a new attempt for the invisible text command.
- Final (`ImageFinal.xcresult`, same simulator): 106 passed, 0 failed, 0 skipped. The same six suites ran, now with 30 tests in `SessionStoreDurabilityTests`.
- Retry scope repeat (`ImageRetryScopeRepeat.xcresult`): IS-9 passed 20 iterations with no failures.
- The UI test captures `missing-image-reattach` from the offline `-image-recovery-fixture`. It checks the prompt, the 44-point hit area, and the absence of Retry. The image selection and duplicate-prevention behavior is covered at the store layer; the test does not use a real photo library or host.

## Independent breaker pass

Evidence bundles are in `.graff/backlog-image-evidence/`. Production mutations were run separately, then reversed with exact inverse edits.

| Mutant | First result | Evidence |
|---|---|---|
| Skip rollback when a batch's second image fails | Killed by IS-1; the first image's bytes leaked | `BreakerCleanup.xcresult` |
| Accept fewer replacement images than requested | Killed by IS-6; an empty selection queued a retry | `BreakerCount.xcresult` |
| Remove the live document's landed-echo check from Retry | Killed by IS-7; an already-landed send queued again | `BreakerEcho.xcresult` |
| Accept commands issued by a different phone in the send ledger | Killed by IS-2; a foreign bubble was restored | `BreakerForeign.xcresult` |
| Bypass the missing-bytes/receipt check in Retry | Killed by IS-4; a second command used the broken ref | `BreakerMissing.xcresult` |
| Bind a receipt to the host and upload ID, but not the filename | Survived all 30 existing durability tests. Not equivalent: a receipt for a different file now suppresses Reattach and permits replay. IS-10 covers both observations. | `BreakerReceiptName.xcresult`, `BreakerReceiptNameRegression.xcresult` |

The original suite killed five of six mutants; IS-10 killed the survivor on re-test (no equivalents or remaining survivors). With production restored, `BreakerRepeat.xcresult` records 20 passes each for IS-10 and IS-11, and `BreakerReplay.xcresult` records 108 passed, 0 failed, 0 skipped across the same six suites as `ImageFinal.xcresult`. The replay includes the original four baseline tests with all assertions intact and a light portrait Reattach screenshot. Real Photos selection, live-host delivery, and the remaining visual matrix were not exercised.

Re-run a narrow probe using the isolated simulator and this command from the worktree root (choose an unused bundle path):

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  scripts/heavy-build.sh xcodebuild test -project apps/ios/Harness.xcodeproj -scheme Harness \
  -destination 'platform=iOS Simulator,id=0036D712-80F4-4FA5-9C84-783BADE495DD' \
  -parallel-testing-enabled NO -derivedDataPath "${TMPDIR%/}/backlog-image-derived" \
  -collect-test-diagnostics never -resultBundlePath /tmp/ImageBreaker.xcresult \
  -only-testing:HarnessTests/SessionStoreDurabilityTests/testRetryCannotUseReceiptForDifferentFileOnSameHost
```
