# iOS image-send durability (#430, #435)

| ID | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IS-1 | Sends two images; the second stash destination cannot be written | No command or pending bubble is created. Only the first image staged for this attempt is rolled back; existing files are intact. | Store + disk | `testSecondAttachmentWriteFailureDoesNotPublishCommandOrRemoveOtherBytes` |
| IS-2 | Reopens a saved document with two attempts for one image, a landed message, and another phone's send | The pending bubble for this device's unresolved message is restored exactly once. | Store + disk | `testRestoredPendingImageSendOnlyShowsOwnUnadoptedMessageOnce` |
| IS-3 | Reopens a saved document after a send expired, with the image still on disk, and taps Retry | The expired message is shown as undeliverable. Retry adds a single new attempt, not a second bubble. | Store + disk | `testRestoredExpiredImageSendCanRetryUsingSavedBytes` |
| IS-4 | Reopens an expired image send with no saved bytes and no upload acknowledgement, then retries | The message remains visible. A retry never republishes the broken reference; recovery requires the file. | Store + disk | `testRestoredMissingImageDoesNotRetryWithTheSameBrokenReference` |

Fixtures use a temporary stash, synthetic commands and no live relay. The adopted-message check uses its stable message ID, the same key the host uses to replace the local echo.
