// Image prompts sent from the phone, across a full disk and a relaunch
// (#430, #435): the store and the disk. Plan:
// docs/test-plans/ios-image-send-durability.md (IS-*). Every test runs in its
// own temporary DocDisk directory with made-up bytes; nothing touches a
// person's app data. A "relaunch" is a second SessionStore for the same chat
// starting from what the first left on disk.

import Foundation
import Loro
import XCTest
@testable import Harness

@MainActor
final class ImageSendDurabilityStoreTests: XCTestCase {
    private typealias F = ImageSendFixture
    private var root: URL!
    private var previousDirectory: URL?
    private var stores: [SessionStore] = []
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    override func setUp() async throws {
        previousDirectory = DocDisk.directoryOverride
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("harness-image-send-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        DocDisk.directoryOverride = root
        UploadStash.writeOverride = nil
    }

    override func tearDown() async throws {
        for store in stores { store.stop() }
        stores = []
        UploadStash.writeOverride = nil
        DocDisk.directoryOverride = previousDirectory
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Fixtures

    private func config() -> AppConfig {
        AppConfig(edgeURL: URL(string: "http://localhost:1")!, mode: .dev,
                  userId: "u", orgId: "o", deviceId: F.phone,
                  deviceName: "Pocket", tokens: nil, devBearer: "u@o")
    }

    private func chat(_ id: String) -> Chat {
        Chat(id: id, deviceId: "dev-studio", title: "Synthetic chat", archived: false, cwd: "/synthetic/project",
             branch: nil, checkoutId: nil, config: nil, lastMessagePreview: nil, lastMessageAt: nil,
             createdAt: 1, spaceId: "space-synthetic", lastSeenAt: nil)
    }

    /// A started store with no host (every upload fails, so bytes stay put),
    /// once its first projection has landed.
    private func launch(_ chatId: String) async throws -> SessionStore {
        let store = SessionStore(chatId: chatId, config: config())
        stores.append(store)
        store.start(holdDial: true)
        try await settle(store)
        return store
    }

    /// Wait (at most 5 s) until no doc work is running or queued: the
    /// projection, a deferred write, Retry's ledger read. Polls; no fixed sleep
    /// decides the outcome.
    private func settle(_ store: SessionStore) async throws {
        var idle = 0
        for _ in 0..<500 {
            try await Task.sleep(for: .milliseconds(10))
            idle = store.docIsBusy ? 0 : idle + 1
            if idle >= 3 { return }
        }
        XCTFail("the store's doc stayed busy")
    }

    private func transfer(_ uploadId: String, _ name: String) -> AttachmentTransfer {
        AttachmentTransfer(uploadId: uploadId, name: name, data: png)
    }

    private func commandKinds(_ store: SessionStore) -> [String] {
        (store.doc.getList(id: "commands").getDeepValue().listValue ?? []).compactMap {
            $0.mapValue?["kind"]?.stringValue
        }
    }

    /// File names in the stash folder, sorted.
    private func stashFiles() -> [String] {
        let dir = root.appendingPathComponent("uploads", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private func stashBytes(_ uploadId: String) -> Data? {
        try? Data(contentsOf: root.appendingPathComponent("uploads/\(uploadId).bin"))
    }

    /// What an earlier session left on disk: a chat doc whose ledger holds
    /// `commands` and whose transcript holds `landed` user messages.
    private func seedChat(_ chatId: String, commands: [[String: Any]], landed: [String] = []) throws {
        let doc = LoroDoc()
        let list = doc.getList(id: "commands")
        for row in commands {
            let map = try list.pushContainer(child: LoroMap())
            for (key, value) in row {
                try map.insert(key: key, v: LoroValue.fromJSON(value))
            }
        }
        let messages = doc.getMovableList(id: "messages")
        for id in landed {
            let map = try messages.insertMapContainer(pos: messages.len(), child: LoroMap())
            try map.insert(key: "id", v: id)
            try map.insert(key: "role", v: "user")
            try map.insert(key: "createdAt", v: Int64(1))
            try map.insert(key: "deviceId", v: F.phone)
            let parts = try map.insertContainer(key: "parts", child: LoroList())
            let part = try parts.insertMapContainer(pos: 0, child: LoroMap())
            try part.insert(key: "id", v: "\(id)-part")
            try part.insert(key: "kind", v: "text")
            try part.insert(key: "text", v: "synthetic prompt")
        }
        doc.commit()
        XCTAssertTrue(DocDisk.saveChat2(doc: doc, id: chatId, cursor: 0, verified: false))
    }

    /// Bytes as an older build stashed them (no manifest).
    private func seedStash(_ uploadId: String) {
        UploadStash.save(uploadId: uploadId, data: png)
        XCTAssertNotNil(stashBytes(uploadId))
    }

    // MARK: A failed save queues nothing (#430)

    /// IS-2: the disk is full. Nothing queued, no bubble, no half-saved
    /// files, the draft stays, and the person is told which image and why.
    func testAFullDiskQueuesNothingAndKeepsTheDraft() async throws {
        UploadStash.writeOverride = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let store = try await launch("chat-full-disk")
        let decision = store.sendWithTransfers(prompt: "synthetic prompt", chat: chat("chat-full-disk"),
                                               live: false, transfers: [transfer("u-full", "synthetic photo.png")])
        try await settle(store)
        XCTAssertEqual(decision, ImageSendDecision(
            queued: false, clearDraft: false,
            notice: "Couldn't save synthetic photo.png on this iPhone to send it: storage is full. Free up space, then send again."))
        XCTAssertTrue(store.pendingSends.isEmpty, "no bubble for a prompt that was not queued")
        XCTAssertEqual(commandKinds(store), [], "no run reaches the ledger")
        XCTAssertNil(store.lastSubmittedMessageId)
        XCTAssertEqual(stashFiles(), [])
    }

    /// IS-3: the stash folder can't be made (a file sits where it goes). The
    /// real write fails; nothing is queued.
    func testAStashFolderThatCannotBeMadeQueuesNothing() async throws {
        try Data("not a folder".utf8).write(to: root.appendingPathComponent("uploads"))
        let store = try await launch("chat-no-folder")
        let decision = store.sendWithTransfers(prompt: "synthetic prompt", chat: chat("chat-no-folder"),
                                               live: false, transfers: [transfer("u-nofolder", "synthetic.png")])
        try await settle(store)
        XCTAssertEqual(decision, ImageSendDecision(
            queued: false, clearDraft: false,
            notice: "Couldn't save synthetic.png on this iPhone to send it: the app couldn't write to its storage. Send again."))
        XCTAssertTrue(store.pendingSends.isEmpty)
        XCTAssertEqual(commandKinds(store), [])
    }

    /// IS-4: the second of three images fails to save while the agent is
    /// busy (a steer). The first is removed again, the third never written;
    /// nothing is queued and the notice names the second.
    func testASecondImageThatFailsLeavesNothingBehind() async throws {
        UploadStash.writeOverride = { data, url in
            if url.lastPathComponent.hasPrefix("u-second") { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: url, options: .atomic)
        }
        let store = try await launch("chat-partial")
        let decision = store.sendWithTransfers(
            prompt: "synthetic prompt", chat: chat("chat-partial"), live: true,
            transfers: [transfer("u-first", "first.png"), transfer("u-second", "second.png"),
                        transfer("u-third", "third.png")])
        try await settle(store)
        XCTAssertEqual(decision.queued, false)
        XCTAssertEqual(decision.clearDraft, false)
        XCTAssertEqual(decision.notice,
                       "Couldn't save second.png on this iPhone to send it: storage is full. Free up space, then send again.")
        XCTAssertTrue(store.pendingSends.isEmpty)
        XCTAssertEqual(commandKinds(store), [])
        XCTAssertEqual(stashFiles(), [], "the first image's files are removed again")
    }

    /// IS-7 (guard): saved, but the host can't be reached. The send stays
    /// queued with its bubble, its bytes stay for the retry, the draft clears.
    func testASavedSendThatCannotReachTheHostKeepsItsBytesAndBubble() async throws {
        let store = try await launch("chat-no-host")
        let decision = store.sendWithTransfers(prompt: "synthetic prompt", chat: chat("chat-no-host"),
                                               live: false, transfers: [transfer("u-nohost", "synthetic.png")])
        try await settle(store)
        XCTAssertEqual(decision, .sent)
        XCTAssertEqual(store.pendingSends.count, 1)
        XCTAssertEqual(commandKinds(store), ["run"])
        XCTAssertEqual(stashBytes("u-nohost"), png)
    }

    /// IS-8, IS-45: staging writes the bytes where every build reads them
    /// (`<id>.bin`, what `load` and an older build's escort open) and a v1
    /// manifest beside them; the listing reads both back.
    func testStagingWritesBytesWhereOlderBuildsReadThemAndAManifest() throws {
        let outcome = UploadStash.stage([transfer("u-stage", "synthetic.png")],
                                        chatId: "chat-stage", messageId: "m-stage")
        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(stashBytes("u-stage"), png)
        XCTAssertEqual(UploadStash.load(uploadId: "u-stage"), png)
        let manifestData = try Data(contentsOf: UploadStash.manifestURL(uploadId: "u-stage"))
        XCTAssertEqual(StashManifest.decode(manifestData),
                       StashManifest(version: 1, chatId: "chat-stage", messageId: "m-stage",
                                     name: "synthetic.png", bytes: png.count))
        let listed = UploadStash.list()
        XCTAssertEqual(listed.map(\.uploadId), ["u-stage"])
        XCTAssertEqual(listed.first?.byteCount, png.count)
        XCTAssertEqual(listed.first?.manifest?.messageId, "m-stage")
    }

    /// IS-43: the listing reads every build's files and ignores the rest: an
    /// older build's bytes without a manifest, a manifest without bytes, an
    /// unreadable manifest, stray files and a folder named like an entry.
    func testTheListingReadsEveryBuildsFilesAndIgnoresTheRest() throws {
        let dir = UploadStash.directory
        try png.write(to: dir.appendingPathComponent("aaa.bin"))
        try png.write(to: dir.appendingPathComponent("bbb.bin"))
        try F.manifest(chat: "c", message: "m", name: "b.png", bytes: png.count).encoded()
            .write(to: dir.appendingPathComponent("bbb.json"))
        try F.manifest(chat: "c", message: "m", name: "c.png").encoded()
            .write(to: dir.appendingPathComponent("ccc.json"))
        try png.write(to: dir.appendingPathComponent("ddd.bin"))
        try Data("{broken".utf8).write(to: dir.appendingPathComponent("ddd.json"))
        try Data().write(to: dir.appendingPathComponent(".DS_Store"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("eee.bin.tmp"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("fff.bin"),
                                                withIntermediateDirectories: true)

        let listed = UploadStash.list().sorted { $0.uploadId < $1.uploadId }
        XCTAssertEqual(listed.map(\.uploadId), ["aaa", "bbb", "ccc", "ddd"])
        XCTAssertEqual(listed.map(\.byteCount), [png.count, png.count, nil, png.count])
        XCTAssertEqual(listed.map { $0.manifest != nil }, [false, true, true, false])
        XCTAssertTrue(listed.allSatisfy { $0.modifiedMs > 0 })
    }

    // MARK: A relaunch rebuilds the bubble and its Retry (#435)

    /// IS-10: send an image prompt, relaunch: the bubble is back once the
    /// store has started, with the same id and text, nothing missing.
    func testARelaunchRebuildsTheSentImagePrompt() async throws {
        let id = "chat-relaunch"
        let first = SessionStore(chatId: id, config: config())
        first.start(holdDial: true)
        try await settle(first)
        first.sendWithTransfers(prompt: "synthetic prompt", chat: chat(id), live: false,
                                transfers: [transfer("u-relaunch", "synthetic.png")])
        let sent = try XCTUnwrap(first.pendingSends.first)
        try await settle(first)
        first.flushToDisk()
        first.stop()

        let second = try await launch(id)
        XCTAssertEqual(second.pendingSends.map(\.messageId), [sent.messageId])
        XCTAssertEqual(second.pendingSends.first?.text, sent.text)
        XCTAssertEqual(Double(second.pendingSends.first?.at ?? 0), Double(sent.at), accuracy: 1_000,
                       "shown at its send time")
        XCTAssertEqual(second.pendingSends.first?.missingImages, [])
        XCTAssertEqual(stashBytes("u-relaunch"), png, "the bytes are still there for the escort")
    }

    /// IS-11, IS-12: one of two images is gone by relaunch. The bubble comes
    /// back naming the missing one.
    func testARelaunchNamesTheImageWhoseBytesAreGone() async throws {
        let id = "chat-missing"
        try seedChat(id, commands: [F.run(id: "c1", messageId: "m1",
                                          images: [("u-kept", "kept.png"), ("u-lost", "lost.png")],
                                          issuedAt: nowMs() - 60_000)])
        seedStash("u-kept")
        let store = try await launch(id)
        XCTAssertEqual(store.pendingSends.map(\.messageId), ["m1"])
        XCTAssertEqual(store.pendingSends.first?.missingImages, ["lost.png"])
    }

    /// IS-13: the host took both prompts before the relaunch, one landed in
    /// the transcript, one applied but not yet synced. No bubble, no Retry,
    /// Retry sends nothing, and both stashes are freed.
    func testARelaunchAfterTheHostTookThePromptShowsNothingAndFreesTheBytes() async throws {
        let id = "chat-accepted"
        let t = nowMs() - 60_000
        try seedChat(id, commands: [
            F.run(id: "c1", messageId: "m-landed", images: [("u-landed", "a.png")], issuedAt: t),
            F.run(id: "c2", messageId: "m-applied", images: [("u-applied", "b.png")], status: "applied", issuedAt: t),
        ], landed: ["m-landed"])
        seedStash("u-landed")
        seedStash("u-applied")
        let store = try await launch(id)
        XCTAssertTrue(store.pendingSends.isEmpty)
        XCTAssertTrue(store.undeliverableSends(now: nowMs()).isEmpty)
        store.retryDelivery()
        try await settle(store)
        XCTAssertEqual(commandKinds(store), ["run", "run"], "Retry sends no second copy")
        XCTAssertNil(stashBytes("u-landed"), "a confirmed send's bytes are freed")
        XCTAssertNil(stashBytes("u-applied"), "the host applied it, so it has the bytes")
    }

    /// IS-14, IS-15: two pending sends in one chat and one in another; the
    /// stash holds all three. Each chat rebuilds only its own, oldest first.
    func testEachChatRebuildsOnlyItsOwnPendingSends() async throws {
        let t = nowMs() - 60_000
        try seedChat("chat-one", commands: [
            F.run(id: "c2", messageId: "one-later", images: [("u-1b", "b.png")], issuedAt: t + 1_000),
            F.run(id: "c1", messageId: "one-earlier", images: [("u-1a", "a.png")], issuedAt: t),
        ])
        try seedChat("chat-two", commands: [
            F.run(id: "c3", messageId: "two-only", images: [("u-2a", "c.png")], issuedAt: t),
        ])
        for id in ["u-1a", "u-1b", "u-2a"] { seedStash(id) }
        let one = try await launch("chat-one")
        let two = try await launch("chat-two")
        XCTAssertEqual(one.pendingSends.map(\.messageId), ["one-earlier", "one-later"])
        XCTAssertEqual(two.pendingSends.map(\.messageId), ["two-only"])
        XCTAssertEqual((one.pendingSends + two.pendingSends).map(\.missingImages), [[], [], []])
    }

    /// IS-16, IS-22: an image send that expired before the relaunch comes
    /// back as Not delivered with its bytes; Retry re-issues it once, and a
    /// second tap sends no third copy.
    func testAnExpiredImageSendComesBackWithRetryAndRetryingTwiceSendsOnce() async throws {
        let id = "chat-expired"
        let issued = nowMs() - F.ttl - 60_000
        try seedChat(id, commands: [F.run(id: "c1", messageId: "m-expired", images: [("u-exp", "a.png")],
                                          issuedAt: issued)])
        seedStash("u-exp")
        let store = try await launch(id)
        XCTAssertEqual(store.pendingSends.map(\.messageId), ["m-expired"])
        XCTAssertEqual(store.undeliverableSends(now: nowMs()), ["m-expired"])
        store.retryDelivery()
        store.retryDelivery()
        try await settle(store)
        XCTAssertEqual(commandKinds(store), ["run", "run"], "one fresh attempt, however often Retry is tapped")
        XCTAssertTrue(store.undeliverableSends(now: nowMs()).isEmpty)
    }

    /// IS-21: an expired image send whose bytes are gone: the bubble says so,
    /// and Retry re-issues nothing (it could never complete).
    func testRetryDoesNotResendASendWhoseImagesAreGone() async throws {
        let id = "chat-expired-gone"
        try seedChat(id, commands: [F.run(id: "c1", messageId: "m-gone", images: [("u-gone", "gone.png")],
                                          issuedAt: nowMs() - F.ttl - 60_000)])
        let store = try await launch(id)
        XCTAssertEqual(store.pendingSends.first?.missingImages, ["gone.png"])
        store.retryDelivery()
        try await settle(store)
        XCTAssertEqual(commandKinds(store), ["run"], "no new attempt for a send that can't carry its image")
    }

    // MARK: The stash is freed when a send is confirmed (IS-30)

    /// IS-30: the host writes the user message while the chat is open. Its
    /// bytes leave the stash without waiting for a relaunch.
    func testConfirmationFreesTheStashWithoutARelaunch() async throws {
        let id = "chat-confirm"
        let store = try await launch(id)
        store.attachView()
        store.sendWithTransfers(prompt: "synthetic prompt", chat: chat(id), live: false,
                                transfers: [transfer("u-confirm", "synthetic.png")])
        try await settle(store)
        let messageId = try XCTUnwrap(store.pendingSends.first?.messageId)
        XCTAssertNotNil(stashBytes("u-confirm"))

        let messages = store.doc.getMovableList(id: "messages")
        let map = try messages.insertMapContainer(pos: messages.len(), child: LoroMap())
        try map.insert(key: "id", v: messageId)
        try map.insert(key: "role", v: "user")
        try map.insert(key: "createdAt", v: nowMs())
        try map.insert(key: "deviceId", v: F.phone)
        let parts = try map.insertContainer(key: "parts", child: LoroList())
        let part = try parts.insertMapContainer(pos: 0, child: LoroMap())
        try part.insert(key: "id", v: "\(messageId)-part")
        try part.insert(key: "kind", v: "text")
        try part.insert(key: "text", v: "synthetic prompt")
        store.doc.commit()
        store.project()

        // The projection runs off the main actor; give it up to 5 s.
        for _ in 0..<500 where !store.pendingSends.isEmpty || stashBytes("u-confirm") != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.pendingSends.isEmpty, "the host's message replaced the bubble")
        XCTAssertNil(stashBytes("u-confirm"), "the confirmed send's bytes are freed")
    }
}
