// What an image prompt sent from this phone owes the person across a full
// disk and a relaunch (#430, #435). Plan and cases:
// docs/test-plans/ios-image-send-durability.md.
//
// - Before a prompt that references images is queued, every image's bytes
//   (and a small manifest) are saved in the stash. If any save fails, nothing
//   is queued, nothing is left half-saved, the draft stays, and the person is
//   told which image and why (`decision(for:)`).
// - The pending bubble and its Retry are rebuilt on launch from what is on
//   disk: the chat's command ledger (saved with the doc) and the stash listing
//   (`rebuild`). A send whose images are gone says so and offers no Retry
//   (`missingNotice`).
// - Stash entries go once the host has the prompt (its message landed, or the
//   host applied the command), when their chat is deleted, or when they age
//   out (`stashToDelete`, `sweepable`), so the stash does not grow forever.
//
// TEST AUTHOR STUBS: every function below returns a placeholder so the tests
// compile and fail. The implementer replaces the bodies.

import Foundation
import Loro

/// Why a stash write failed, as the person is told.
enum StashFailureReason: Equatable {
    /// The device has no space left (ENOSPC, NSFileWriteOutOfSpaceError).
    case outOfSpace
    /// Anything else: the folder is missing or not writable, permissions.
    case unwritable
}

/// The result of saving one send's images before it is queued.
enum StashOutcome: Equatable {
    case saved
    /// `names` holds the image whose save failed (the first failure stops the
    /// stage; earlier images of the same send are removed again).
    case failed(names: [String], reason: StashFailureReason)
}

/// What the composer does after `SessionStore.sendWithTransfers`.
struct ImageSendDecision: Equatable {
    /// A run or steer command was written to the ledger and a bubble shown.
    var queued: Bool
    /// The composer clears its text and attachments.
    var clearDraft: Bool
    /// Shown to the person in the composer; nil when there is nothing to say.
    var notice: String?

    static let sent = ImageSendDecision(queued: true, clearDraft: true, notice: nil)
    /// Refused before anything was written (a closed remote-control gate,
    /// which explains itself).
    static let refused = ImageSendDecision(queued: false, clearDraft: false, notice: nil)
}

/// The stash's per-upload metadata, stored beside the bytes as
/// `<uploadId>.json`. Bytes stay at `<uploadId>.bin`, where builds without
/// manifests read them.
struct StashManifest: Equatable {
    static let currentVersion = 1

    var version: Int
    var chatId: String
    var messageId: String
    var name: String
    /// The bytes file's expected length; a shorter or longer file is not
    /// trusted.
    var bytes: Int

    /// Lenient: a newer build's manifest with extra keys still reads; one
    /// that is not a JSON object, lacks a key, has a wrong type or a version
    /// below 1 reads as nil (treated like a stash entry with no manifest).
    static func decode(_ data: Data) -> StashManifest? {
        nil // STUB
    }

    /// JSON object with keys `v`, `chatId`, `messageId`, `name`, `bytes`.
    func encoded() -> Data {
        Data() // STUB
    }
}

/// One upload in the stash directory, as `UploadStash.list()` reads it.
struct StashEntry: Equatable {
    let uploadId: String
    /// Length of `<uploadId>.bin`; nil when there is no bytes file.
    let byteCount: Int?
    /// Nil when there is no manifest or it does not decode.
    let manifest: StashManifest?
    /// The newer of the two files' modification times, in ms since 1970.
    let modifiedMs: Int64
}

/// What a pending send's row says when its images are gone.
struct PendingSendNotice: Equatable {
    let text: String
    let offersRetry: Bool
}

enum PendingImageSends {
    /// How long a send that can no longer run (rejected, expired) keeps its
    /// bubble, its Retry and its bytes after its latest attempt.
    static let keepFailedMs: Int64 = 7 * 86_400_000

    /// The composer's next step from the stash outcome.
    static func decision(for outcome: StashOutcome) -> ImageSendDecision {
        .sent // STUB
    }

    /// Classify a thrown write error.
    static func failureReason(_ error: Error) -> StashFailureReason {
        .unwritable // STUB
    }

    /// Rebuild this device's unconfirmed sends for one chat from its ledger
    /// (`commands`, as `doc.getList(id: "commands").getDeepValue()`), the ids
    /// of messages already in its transcript (`landed`) and the stash listing.
    /// One `PendingSend` per message id, oldest first.
    static func rebuild(commands: [LoroValue], landed: Set<String>, deviceId: String,
                        now: Int64, stash: [StashEntry]) -> [PendingSend] {
        [] // STUB
    }

    /// The row's notice when some of a send's images are no longer on the
    /// phone; nil when none are missing.
    static func missingNotice(_ missingImages: [String]) -> PendingSendNotice? {
        nil // STUB
    }

    /// Upload ids this chat's store may delete: sends the host has (landed or
    /// applied), sends no longer kept (cancelled, superseded, failed past
    /// `keepFailedMs`), and this chat's own entries no command references
    /// once older than `commandDefaultTtlMs`. Never another chat's entries.
    static func stashToDelete(chatId: String, commands: [LoroValue], landed: Set<String>,
                              deviceId: String, now: Int64, stash: [StashEntry]) -> Set<String> {
        [] // STUB
    }

    /// Upload ids to delete when a chat is deleted (not archived).
    static func stashToDelete(forRemovedChat chatId: String, stash: [StashEntry]) -> Set<String> {
        [] // STUB
    }

    /// Launch-time sweep across all chats: entries without a manifest older
    /// than `commandDefaultTtlMs`; entries with one older than
    /// `keepFailedMs + commandDefaultTtlMs`.
    static func sweepable(stash: [StashEntry], now: Int64) -> Set<String> {
        [] // STUB
    }
}
