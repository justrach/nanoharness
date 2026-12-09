// Image prompts sent from the phone, across a full disk and a relaunch
// (#430, #435): the pure rules. Plan: docs/test-plans/ios-image-send-durability.md
// (IS-*). Synthetic ids, names and bytes only; a fixed clock.

import Foundation
import Loro
import XCTest
@testable import Harness

/// Ledger rows and stash entries shaped as the store reads them.
enum ImageSendFixture {
    static let phone = "phone-synthetic"
    static let ttl = commandDefaultTtlMs

    static func ref(_ uploadId: String, _ name: String) -> String {
        UploadStash.pendingRef(uploadId: uploadId, name: name)
    }

    /// The prompt text a send with these images carries (and its bubble shows).
    static func prompt(_ body: String, images: [(String, String)]) -> String {
        withAttachments(text: body, paths: images.map { ref($0.0, $0.1) })
    }

    /// One `run` command as `SessionStore.queueCommand` writes it.
    static func run(id: String, messageId: String, body: String = "synthetic prompt",
                    images: [(String, String)] = [], status: String? = "pending",
                    issuedAt: Int64, expiresAt: Int64? = nil,
                    issuedBy: String = phone) -> [String: Any] {
        var row: [String: Any] = [
            "id": id,
            "kind": "run",
            "issuedBy": issuedBy,
            "issuedAt": issuedAt,
            "expiresAt": expiresAt ?? issuedAt + ttl,
            "payload": [
                "kind": "run",
                "messageId": messageId,
                "request": [
                    "prompt": prompt(body, images: images),
                    "attachments": images.map { ref($0.0, $0.1) },
                ] as [String: Any],
            ] as [String: Any],
        ]
        if let status { row["status"] = status }
        return row
    }

    /// One `steer` command: its refs ride only the prompt's trailer.
    static func steer(id: String, messageId: String, body: String = "synthetic follow-up",
                      images: [(String, String)] = [], status: String = "pending",
                      issuedAt: Int64, issuedBy: String = phone) -> [String: Any] {
        [
            "id": id,
            "kind": "steer",
            "issuedBy": issuedBy,
            "issuedAt": issuedAt,
            "expiresAt": issuedAt + ttl,
            "status": status,
            "payload": [
                "kind": "steer",
                "messageId": messageId,
                "prompt": prompt(body, images: images),
            ] as [String: Any],
        ]
    }

    static func ledger(_ rows: [[String: Any]]) -> [LoroValue] {
        rows.map { LoroValue.fromJSON($0) }
    }

    static func manifest(chat: String, message: String, name: String,
                         bytes: Int = 4, version: Int = StashManifest.currentVersion) -> StashManifest {
        StashManifest(version: version, chatId: chat, messageId: message, name: name, bytes: bytes)
    }

    static func entry(_ uploadId: String, bytes: Int? = 4, manifest: StashManifest? = nil,
                      modifiedMs: Int64) -> StashEntry {
        StashEntry(uploadId: uploadId, byteCount: bytes, manifest: manifest, modifiedMs: modifiedMs)
    }
}

/// `PendingSend` is not Equatable; compare what a row shows.
struct PendingRow: Equatable {
    let messageId: String
    let text: String
    let at: Int64
    let started: Int64
    let missing: [String]

    init(_ send: PendingSend) {
        messageId = send.messageId
        text = send.text
        at = send.at
        started = send.started
        missing = send.missingImages
    }

    init(messageId: String, text: String, at: Int64, started: Int64, missing: [String] = []) {
        self.messageId = messageId
        self.text = text
        self.at = at
        self.started = started
        self.missing = missing
    }
}

final class ImageSendDurabilityTests: XCTestCase {
    private typealias F = ImageSendFixture
    private let chat = "chat-synthetic-a"
    private let otherChat = "chat-synthetic-b"
    /// A fixed clock: 2026-11-01T00:00:00Z.
    private let now: Int64 = 1_793_491_200_000

    private func rebuild(_ rows: [[String: Any]], landed: Set<String> = [],
                         stash: [StashEntry] = []) -> [PendingRow] {
        PendingImageSends.rebuild(commands: F.ledger(rows), landed: landed, deviceId: F.phone,
                                  now: now, stash: stash).map(PendingRow.init)
    }

    // MARK: Saving before queueing (#430)

    /// IS-1 (guard): every image saved, so the send goes and the draft clears.
    func testSavedImagesQueueTheSendAndClearTheDraft() {
        XCTAssertEqual(PendingImageSends.decision(for: .saved), .sent)
        XCTAssertEqual(ImageSendDecision.sent, ImageSendDecision(queued: true, clearDraft: true, notice: nil))
    }

    /// IS-2: no space left. Nothing is queued, the draft stays, and the
    /// person reads which image and why, with a remedy that applies.
    func testOutOfSpaceKeepsTheDraftAndSaysWhichImageAndWhy() {
        XCTAssertEqual(
            PendingImageSends.decision(for: .failed(names: ["synthetic photo.png"], reason: .outOfSpace)),
            ImageSendDecision(queued: false, clearDraft: false,
                              notice: "Couldn't save synthetic photo.png on this iPhone to send it: storage is full. Free up space, then send again."))
    }

    /// IS-3: any other write failure (folder missing, not writable). The name
    /// is shown as typed, whatever its script.
    func testAnUnwritableStashKeepsTheDraftAndSaysWhy() {
        XCTAssertEqual(
            PendingImageSends.decision(for: .failed(names: ["café 写真.png"], reason: .unwritable)),
            ImageSendDecision(queued: false, clearDraft: false,
                              notice: "Couldn't save café 写真.png on this iPhone to send it: the app couldn't write to its storage. Send again."))
    }

    /// IS-5: which errors read as a full disk.
    func testWriteErrorsAreClassifiedByCause() {
        let outOfSpace: [Error] = [
            CocoaError(.fileWriteOutOfSpace),
            POSIXError(.ENOSPC),
            NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)),
            NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                    userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)]),
        ]
        for error in outOfSpace {
            XCTAssertEqual(PendingImageSends.failureReason(error), .outOfSpace, "\(error)")
        }
        let unwritable: [Error] = [
            CocoaError(.fileWriteNoPermission),
            CocoaError(.fileNoSuchFile),
            POSIXError(.ENOTDIR),
            POSIXError(.EACCES),
            NSError(domain: "synthetic", code: 1),
        ]
        for error in unwritable {
            XCTAssertEqual(PendingImageSends.failureReason(error), .unwritable, "\(error)")
        }
    }

    // MARK: Rebuilding pending sends after a relaunch (#435)

    /// IS-10: a pending image send whose bytes are on disk comes back as it
    /// was sent: same id, same text, its send time; nothing missing.
    func testAPendingImageSendIsRebuiltWithItsBytesPresent() {
        let sentAt = now - 60_000
        let rows = rebuild([F.run(id: "c1", messageId: "m1", images: [("u1", "synthetic.png")], issuedAt: sentAt)],
                           stash: [F.entry("u1", manifest: F.manifest(chat: chat, message: "m1", name: "synthetic.png"),
                                           modifiedMs: sentAt)])
        XCTAssertEqual(rows, [PendingRow(messageId: "m1",
                                         text: F.prompt("synthetic prompt", images: [("u1", "synthetic.png")]),
                                         at: sentAt, started: sentAt)])
    }

    /// IS-11: the bytes are gone. The send still comes back, naming the image.
    func testAPendingImageSendWhoseBytesAreGoneSaysWhichImage() {
        let sentAt = now - 60_000
        let rows = rebuild([F.run(id: "c1", messageId: "m1", images: [("u1", "synthetic.png")], issuedAt: sentAt)])
        XCTAssertEqual(rows.map(\.messageId), ["m1"])
        XCTAssertEqual(rows.first?.missing, ["synthetic.png"])
    }

    /// IS-12, IS-44: of three images one is present, one has no bytes file
    /// (a manifest only) and one is shorter than its manifest says (a
    /// truncated write). Only the present one counts.
    func testOnlyTheMissingImagesOfSeveralAreNamed() {
        let sentAt = now - 60_000
        let images = [("u1", "first.png"), ("u2", "second.png"), ("u3", "third.png")]
        let rows = rebuild(
            [F.run(id: "c1", messageId: "m1", images: images, issuedAt: sentAt)],
            stash: [
                F.entry("u1", bytes: 4, manifest: F.manifest(chat: chat, message: "m1", name: "first.png", bytes: 4),
                        modifiedMs: sentAt),
                F.entry("u2", bytes: nil, manifest: F.manifest(chat: chat, message: "m1", name: "second.png"),
                        modifiedMs: sentAt),
                F.entry("u3", bytes: 2, manifest: F.manifest(chat: chat, message: "m1", name: "third.png", bytes: 4),
                        modifiedMs: sentAt),
            ])
        XCTAssertEqual(rows.first?.missing, ["second.png", "third.png"])
    }

    /// IS-12: an older build's stash entry (bytes, no manifest) counts as present.
    func testAnOlderBuildsStashEntryCountsAsPresent() {
        let sentAt = now - 60_000
        let rows = rebuild([F.run(id: "c1", messageId: "m1", images: [("u1", "legacy.png")], issuedAt: sentAt)],
                           stash: [F.entry("u1", bytes: 9, manifest: nil, modifiedMs: sentAt)])
        XCTAssertEqual(rows.map(\.messageId), ["m1"])
        XCTAssertEqual(rows.first?.missing, [])
    }

    /// IS-13: the host already has the prompt: its message is in the
    /// transcript, or the host applied the command (the message has not
    /// synced yet), or one of several attempts was applied. No bubble, no Retry.
    func testAPromptTheHostAcceptedIsNotRebuilt() {
        let t = now - 3 * 60_000
        let rows = rebuild([
            F.run(id: "c1", messageId: "landed", images: [("u1", "a.png")], issuedAt: t),
            F.run(id: "c2", messageId: "applied", images: [("u2", "b.png")], status: "applied", issuedAt: t),
            F.run(id: "c3", messageId: "retried", status: "rejected", issuedAt: t - ImageSendFixture.ttl),
            F.run(id: "c4", messageId: "retried", status: "applied", issuedAt: t),
            // Control: a send the host has not taken still comes back.
            F.run(id: "c5", messageId: "still-waiting", issuedAt: t),
        ], landed: ["landed"])
        XCTAssertEqual(rows.map(\.messageId), ["still-waiting"])
    }

    /// IS-14: two pending sends in one chat come back oldest first; another
    /// device's sends and commands that are not prompts do not.
    func testTwoPendingSendsInOneChatComeBackOldestFirst() {
        let rows = rebuild([
            F.run(id: "c2", messageId: "second", images: [("u2", "b.png")], issuedAt: now - 1_000),
            F.run(id: "c1", messageId: "first", images: [("u1", "a.png")], issuedAt: now - 2_000),
            F.run(id: "c3", messageId: "from-the-mac", issuedAt: now - 1_500, issuedBy: "mac-synthetic"),
            ["id": "c4", "kind": "interrupt", "issuedBy": F.phone, "issuedAt": now - 900,
             "expiresAt": now + F.ttl, "status": "pending", "payload": ["kind": "interrupt"]] as [String: Any],
            ["id": "c5", "kind": "respondInput", "issuedBy": F.phone, "issuedAt": now - 800,
             "expiresAt": now + F.ttl, "status": "pending",
             "payload": ["kind": "respondInput", "requestId": "q1", "answers": [] as [Any]] as [String: Any]] as [String: Any],
        ], stash: [F.entry("u1", modifiedMs: now - 2_000), F.entry("u2", modifiedMs: now - 1_000)])
        XCTAssertEqual(rows.map(\.messageId), ["first", "second"])
        XCTAssertEqual(rows.map(\.missing), [[], []])
    }

    /// IS-16, IS-17: a send that can no longer run (the host rejected or
    /// expired it, or it is pending past its TTL) comes back, so the chat
    /// reads Not delivered with Retry. One the phone cancelled, or one the
    /// host superseded, does not. A status this build doesn't know comes back.
    func testASendThatCanNoLongerRunComesBackForRetry() {
        let day = ImageSendFixture.ttl
        let rows = rebuild([
            F.run(id: "c1", messageId: "rejected", status: "rejected", issuedAt: now - 60_000),
            F.run(id: "c2", messageId: "expired", status: "expired", issuedAt: now - day - 60_000),
            F.run(id: "c3", messageId: "stale", status: "pending", issuedAt: now - day - 60_000),
            F.run(id: "c4", messageId: "no-status", status: nil, issuedAt: now - 50_000),
            F.run(id: "c5", messageId: "cancelled", status: "cancelled", issuedAt: now - 60_000),
            F.run(id: "c6", messageId: "superseded", status: "superseded", issuedAt: now - 60_000),
            F.run(id: "c7", messageId: "future", status: "accepted-by-a-newer-host", issuedAt: now - 40_000),
        ])
        XCTAssertEqual(rows.map(\.messageId), ["expired", "stale", "rejected", "no-status", "future"])
        let undeliverable = SessionStore.undeliverable(pending: rows.map(\.messageId),
                                                       commands: F.ledger([
                                                           F.run(id: "c1", messageId: "rejected", status: "rejected", issuedAt: now - 60_000),
                                                           F.run(id: "c2", messageId: "expired", status: "expired", issuedAt: now - day - 60_000),
                                                           F.run(id: "c3", messageId: "stale", status: "pending", issuedAt: now - day - 60_000),
                                                       ]),
                                                       deviceId: F.phone, now: now)
        XCTAssertTrue(undeliverable.isSuperset(of: ["rejected", "expired", "stale"]))
    }

    /// IS-18: a failed send is kept for `keepFailedMs` after its latest
    /// attempt, then no longer rebuilt (its bytes go too, IS-32).
    func testAFailedSendIsKeptForAWeekAfterItsLastAttempt() {
        let keep = PendingImageSends.keepFailedMs
        XCTAssertEqual(keep, 7 * 86_400_000)
        let rows = rebuild([
            F.run(id: "c1", messageId: "at-the-bound", status: "rejected", issuedAt: now - keep),
            F.run(id: "c2", messageId: "past-the-bound", status: "rejected", issuedAt: now - keep - 1),
            F.run(id: "c3", messageId: "expired-long-ago", status: "expired", issuedAt: now - keep - ImageSendFixture.ttl),
        ])
        XCTAssertEqual(rows.map(\.messageId), ["at-the-bound"])
    }

    /// IS-19: a send Retry re-issued is one bubble: shown at its first send
    /// time, with the grace clock from its latest attempt.
    func testAReissuedSendIsOneBubbleFromItsFirstSendTime() {
        let first = now - ImageSendFixture.ttl - 120_000
        let retried = now - 30_000
        let rows = rebuild([
            F.run(id: "c1", messageId: "m1", images: [("u1", "a.png")], status: "expired", issuedAt: first),
            F.run(id: "c2", messageId: "m1", images: [("u1", "a.png")], issuedAt: retried),
        ], stash: [F.entry("u1", modifiedMs: first)])
        XCTAssertEqual(rows, [PendingRow(messageId: "m1",
                                         text: F.prompt("synthetic prompt", images: [("u1", "a.png")]),
                                         at: first, started: retried)])
    }

    /// IS-20: a text-only send waiting at relaunch comes back the same way.
    func testATextOnlySendComesBackToo() {
        let rows = rebuild([F.steer(id: "c1", messageId: "m1", body: "synthetic follow-up", issuedAt: now - 5_000)])
        XCTAssertEqual(rows, [PendingRow(messageId: "m1", text: "synthetic follow-up",
                                         at: now - 5_000, started: now - 5_000)])
    }

    /// IS-20: a steer's images are read from its prompt's trailer.
    func testASteersImagesAreReadFromItsPrompt() {
        let rows = rebuild([F.steer(id: "c1", messageId: "m1",
                                    images: [("u1", "kept.png"), ("u2", "lost.png")], issuedAt: now - 5_000)],
                           stash: [F.entry("u1", modifiedMs: now - 5_000)])
        XCTAssertEqual(rows.first?.missing, ["lost.png"])
    }

    /// IS-46: malformed ledger rows (no payload, no message id, no issuer,
    /// not a map, wrong types) are skipped without a crash.
    func testMalformedLedgerRowsAreSkipped() {
        let commands: [LoroValue] = [
            .null,
            .string(value: "not a command"),
            .fromJSON(["id": "c1", "kind": "run", "issuedBy": F.phone, "status": "pending"] as [String: Any]),
            .fromJSON(["id": "c2", "kind": "run", "issuedBy": F.phone, "status": "pending",
                       "payload": ["kind": "run"]] as [String: Any]),
            .fromJSON(["id": "c3", "kind": "run", "status": "pending",
                       "payload": ["kind": "run", "messageId": "no-issuer"]] as [String: Any]),
            .fromJSON(["id": "c4", "kind": "run", "issuedBy": F.phone, "status": 7, "issuedAt": "yesterday",
                       "payload": ["kind": "run", "messageId": 42, "request": "nope"] as [String: Any]] as [String: Any]),
        ] + F.ledger([F.run(id: "c5", messageId: "good", issuedAt: now - 1_000)])
        let rows = PendingImageSends.rebuild(commands: commands, landed: [], deviceId: F.phone,
                                             now: now, stash: []).map(PendingRow.init)
        XCTAssertEqual(rows.map(\.messageId), ["good"])
    }

    /// IS-11: what the row says when images are gone. It names them, says
    /// why they can't go, offers the remedy that applies and no Retry.
    func testMissingImagesSayWhatIsGoneAndOfferNoRetry() {
        XCTAssertNil(PendingImageSends.missingNotice([]))
        XCTAssertEqual(PendingImageSends.missingNotice(["synthetic.png"]),
                       PendingSendNotice(text: "synthetic.png is no longer on this iPhone, so it can't be sent. Attach it again in a new message.",
                                         offersRetry: false))
        XCTAssertEqual(PendingImageSends.missingNotice(["a.png", "b.png"]),
                       PendingSendNotice(text: "2 images are no longer on this iPhone, so they can't be sent. Attach them again in a new message.",
                                         offersRetry: false))
    }

    // MARK: Cleaning the stash (so it does not grow forever)

    /// IS-30..IS-34: what one chat's store frees.
    func testAChatFreesTheBytesOfSendsTheHostHasAndKeepsTheRest() {
        let day = ImageSendFixture.ttl
        let keep = PendingImageSends.keepFailedMs
        let m = { (message: String, name: String) in F.manifest(chat: self.chat, message: message, name: name) }
        let commands: [[String: Any]] = [
            F.run(id: "c1", messageId: "landed", images: [("landed-1", "a.png"), ("landed-2", "b.png")], issuedAt: now - 60_000),
            F.run(id: "c2", messageId: "applied", images: [("applied-1", "c.png")], status: "applied", issuedAt: now - 60_000),
            F.run(id: "c3", messageId: "waiting", images: [("waiting-1", "d.png")], issuedAt: now - 60_000),
            F.run(id: "c4", messageId: "failed", images: [("failed-1", "e.png")], status: "rejected", issuedAt: now - day),
            F.run(id: "c5", messageId: "old-failure", images: [("old-1", "f.png")], status: "rejected", issuedAt: now - keep - 1),
            F.run(id: "c6", messageId: "cancelled", images: [("cancelled-1", "g.png")], status: "cancelled", issuedAt: now - 60_000),
        ]
        let stash: [StashEntry] = [
            F.entry("landed-1", manifest: m("landed", "a.png"), modifiedMs: now - 60_000),
            F.entry("landed-2", manifest: nil, modifiedMs: now - 60_000),   // an older build's entry, referenced here
            F.entry("applied-1", manifest: m("applied", "c.png"), modifiedMs: now - 60_000),
            F.entry("waiting-1", manifest: m("waiting", "d.png"), modifiedMs: now - 60_000),
            F.entry("failed-1", manifest: m("failed", "e.png"), modifiedMs: now - day),
            F.entry("old-1", manifest: m("old-failure", "f.png"), modifiedMs: now - keep - 1),
            F.entry("cancelled-1", manifest: m("cancelled", "g.png"), modifiedMs: now - 60_000),
            // This chat's bytes no command names: the send never reached the ledger.
            F.entry("orphan-old", manifest: m("never-queued", "h.png"), modifiedMs: now - day - 1),
            F.entry("orphan-new", manifest: m("still-queueing", "i.png"), modifiedMs: now - 1_000),
            // Not this chat's, or not known to be: never freed here.
            F.entry("other-chat", manifest: F.manifest(chat: otherChat, message: "x", name: "j.png"),
                    modifiedMs: now - keep - day),
            F.entry("unknown-legacy", manifest: nil, modifiedMs: now - keep - day),
        ]
        let freed = PendingImageSends.stashToDelete(chatId: chat, commands: F.ledger(commands), landed: ["landed"],
                                                    deviceId: F.phone, now: now, stash: stash)
        XCTAssertEqual(freed, ["landed-1", "landed-2", "applied-1", "old-1", "cancelled-1", "orphan-old"])
    }

    /// IS-35: deleting a chat frees its entries only.
    func testDeletingAChatFreesOnlyItsOwnBytes() {
        let stash: [StashEntry] = [
            F.entry("a-1", manifest: F.manifest(chat: chat, message: "m1", name: "a.png"), modifiedMs: now),
            F.entry("a-2", bytes: nil, manifest: F.manifest(chat: chat, message: "m2", name: "b.png"), modifiedMs: now),
            F.entry("b-1", manifest: F.manifest(chat: otherChat, message: "m3", name: "c.png"), modifiedMs: now),
            F.entry("legacy", manifest: nil, modifiedMs: now),
        ]
        XCTAssertEqual(PendingImageSends.stashToDelete(forRemovedChat: chat, stash: stash), ["a-1", "a-2"])
        XCTAssertEqual(PendingImageSends.stashToDelete(forRemovedChat: "chat-synthetic-none", stash: stash), [])
    }

    /// IS-35: archiving is not deleting. An archived chat's waiting image
    /// send keeps its bytes through the launch sweep and comes back when the
    /// chat is opened.
    func testAnArchivedChatsPendingSendKeepsItsBytes() {
        let sentAt = now - 2 * ImageSendFixture.ttl
        let stash = [F.entry("u1", manifest: F.manifest(chat: chat, message: "m1", name: "a.png"), modifiedMs: sentAt)]
        XCTAssertEqual(PendingImageSends.sweepable(stash: stash, now: now), [])
        let rows = rebuild([F.run(id: "c1", messageId: "m1", images: [("u1", "a.png")], status: "expired", issuedAt: sentAt)],
                           stash: stash)
        XCTAssertEqual(rows.map(\.missing), [[]])
    }

    /// IS-36: the launch sweep. An older build's entry (no manifest) goes
    /// after the command TTL, as before; an entry with a manifest stays as
    /// long as a failed send can still be retried, plus one TTL.
    func testTheLaunchSweepAgesOutOnlyWhatNoSendCanUse() {
        let day = ImageSendFixture.ttl
        let keep = PendingImageSends.keepFailedMs
        let man = F.manifest(chat: chat, message: "m", name: "a.png")
        let stash: [StashEntry] = [
            F.entry("legacy-old", manifest: nil, modifiedMs: now - day - 1),
            F.entry("legacy-new", manifest: nil, modifiedMs: now - day + 1),
            F.entry("kept-old", manifest: man, modifiedMs: now - keep - day - 1),
            F.entry("kept-new", manifest: man, modifiedMs: now - keep - day + 1),
            F.entry("manifest-only-old", bytes: nil, manifest: man, modifiedMs: now - keep - day - 1),
        ]
        XCTAssertEqual(PendingImageSends.sweepable(stash: stash, now: now),
                       ["legacy-old", "kept-old", "manifest-only-old"])
    }

    // MARK: Storage format (IS-40..IS-42)

    /// IS-40: a manifest round-trips, as a JSON object with the documented keys.
    func testAManifestRoundTrips() throws {
        let manifest = F.manifest(chat: chat, message: "m1", name: "café 写真.png", bytes: 1_234)
        let data = manifest.encoded()
        XCTAssertEqual(StashManifest.decode(data), manifest)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["v"] as? Int, 1)
        XCTAssertEqual(object["chatId"] as? String, chat)
        XCTAssertEqual(object["messageId"] as? String, "m1")
        XCTAssertEqual(object["name"] as? String, "café 写真.png")
        XCTAssertEqual(object["bytes"] as? Int, 1_234)
    }

    /// IS-41: a newer build's manifest (higher version, extra keys) still
    /// reads what this build knows.
    func testANewerBuildsManifestStillReads() {
        let json = #"{"v":2,"chatId":"chat-synthetic-a","messageId":"m1","name":"a.png","bytes":4,"sha256":"00ff","thumbnail":{"w":64,"h":64}}"#
        XCTAssertEqual(StashManifest.decode(Data(json.utf8)),
                       StashManifest(version: 2, chatId: "chat-synthetic-a", messageId: "m1", name: "a.png", bytes: 4))
    }

    /// IS-42: anything else reads as no manifest, never a crash.
    func testAnUnreadableManifestReadsAsNone() {
        let bad = [
            "",
            "not json",
            "[]",
            "{}",
            "null",
            #"{"v":1,"chatId":"c","messageId":"m","name":"a.png""#,
            #"{"v":1,"chatId":"c","messageId":"m","bytes":4}"#,
            #"{"v":1,"chatId":"c","messageId":"m","name":"a.png","bytes":"4"}"#,
            #"{"v":"1","chatId":"c","messageId":"m","name":"a.png","bytes":4}"#,
            #"{"v":0,"chatId":"c","messageId":"m","name":"a.png","bytes":4}"#,
            #"{"v":1,"chatId":"c","messageId":"m","name":"a.png","bytes":-1}"#,
            #"{"v":1,"chatId":"","messageId":"m","name":"a.png","bytes":4}"#,
            #"{"v":1,"chatId":"c","messageId":"","name":"a.png","bytes":4}"#,
            #"{"v":1,"chatId":"c","messageId":"m","name":"","bytes":4}"#,
        ]
        for text in bad {
            XCTAssertNil(StashManifest.decode(Data(text.utf8)), text)
        }
        XCTAssertNil(StashManifest.decode(Data([0xFF, 0xFE, 0x00, 0x01])))
        // Control: the same keys, well formed, do read.
        XCTAssertNotNil(StashManifest.decode(Data(#"{"v":1,"chatId":"c","messageId":"m","name":"a.png","bytes":0}"#.utf8)))
    }
}
