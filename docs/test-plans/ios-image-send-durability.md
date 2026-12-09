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
| IS-UI-1 | Opens a synthetic transcript with a missing image send | The original text is visible and the status strip offers one 44-point Reattach action, not Retry. | iOS UI | `ImageRecoveryUITests.testMissingImageShowsReattachInsteadOfRetry` |

Fixtures use a temporary stash, synthetic commands and no live relay. The adopted-message check uses its stable message ID, the same key the host uses to replace the local echo.

## Local evidence

- Before (`34a1310b`, `ImageBefore.xcresult`): IS-1 through IS-4 all failed; their assertions are unchanged.
- After (`ImageAfter.xcresult`, isolated iPhone 17 / iOS 27.2): 105 passed, 0 failed, 0 skipped. This covers `SessionStoreDurabilityTests` (29), `NetworkReliabilityTests` (29), `RemoteControlGateTests` (36), `DocLockMainActorTests` (7), `ImageRecoveryUITests` (1), and `RemoteControlGateUITests` (3).
- Repeat (`ImageRepeat.xcresult`): IS-1 through IS-8 passed 20 iterations each (160 executions; no failures).
- The UI test captures `missing-image-reattach` from the offline `-image-recovery-fixture`. It checks the prompt, the 44-point hit area, and the absence of Retry. The image selection and duplicate-prevention behavior is covered at the store layer; the test does not use a real photo library or host.
