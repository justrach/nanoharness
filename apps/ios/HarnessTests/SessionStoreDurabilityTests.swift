import Loro
import XCTest
@testable import Harness

@MainActor
final class SessionStoreDurabilityTests: XCTestCase {
    private func config() -> AppConfig {
        AppConfig(edgeURL: URL(string: "http://localhost:1")!, mode: .dev,
                  userId: "u", orgId: "o", deviceId: "phone",
                  deviceName: "phone", tokens: nil, devBearer: "u@o")
    }

    private func appendEntry(_ store: SessionStore, id: String, text: String) throws {
        let list = store.doc.getMovableList(id: "messages")
        let map = try list.insertMapContainer(pos: list.len(), child: LoroMap())
        try map.insert(key: "id", v: id)
        try map.insert(key: "role", v: "assistant")
        try map.insert(key: "createdAt", v: Int64(1))
        try map.insert(key: "deviceId", v: "remote")
        let parts = try map.insertContainer(key: "parts", child: LoroList())
        let part = try parts.insertMapContainer(pos: 0, child: LoroMap())
        try part.insert(key: "id", v: "\(id)-part")
        try part.insert(key: "kind", v: "text")
        try part.insert(key: "text", v: text)
    }

    func testRunAndSteerEchoWithoutReadingCommandHistory() throws {
        let store = SessionStore(chatId: "echo-history", config: config())
        defer { store.stop() }
        try checkLocalEchoCost(store)
        XCTAssertTrue(store.questionCommands.isEmpty)
    }

    func testQuestionWritesRefreshImmediatelyAlongsideRunAndSteer() throws {
        let store = SessionStore(chatId: "echo-questions", config: config())
        defer { store.stop() }
        store.respondInput(requestId: "first", answers: [UserInputAnswer(questionId: "q", labels: ["Blue"])])
        let answer = try XCTUnwrap(store.questionCommands.first)
        XCTAssertEqual(answer.kind, .answer)
        XCTAssertEqual(answer.requestId, "first")
        XCTAssertEqual(answer.labels, ["Blue"])
        XCTAssertEqual(answer.status, "pending")
        try checkLocalEchoCost(store)
        XCTAssertEqual(store.questionCommands, [answer])
        store.dismissInput(requestId: "second")
        XCTAssertEqual(store.questionCommands.map(\.kind), [.answer, .dismiss])
        XCTAssertEqual(store.questionCommands.map(\.requestId), ["first", "second"])
        XCTAssertEqual(store.questionCommands.last?.status, "pending")
    }

    /// A free document exercises synchronous local writes. No host, room or disk is involved.
    /// A full question refresh on this same ledger gives a machine-relative cost baseline.
    private func checkLocalEchoCost(_ store: SessionStore) throws {
        let chat = Chat(id: store.chatId, deviceId: "desk", title: "Echo", archived: false,
                        cwd: nil, branch: nil, checkoutId: nil, config: nil, lastMessagePreview: nil,
                        lastMessageAt: nil, createdAt: 1, spaceId: nil, lastSeenAt: nil)
        let commands = store.doc.getList(id: "commands")
        for i in 0..<512 {
            try addImageRun(to: store, id: "run-\(i)", message: "previous-\(i)", upload: "image-\(i)")
        }
        store.doc.commit()
        let startCount = Int(commands.len())
        let questions = store.questionCommands
        var refresh: [UInt64] = []
        var runs: [UInt64] = []
        var steers: [UInt64] = []
        for i in 0..<7 {
            let before = DispatchTime.now().uptimeNanoseconds
            store.refreshQuestionCommands()
            refresh.append(DispatchTime.now().uptimeNanoseconds - before)
            for steer in [false, true] {
                let prompt = steer ? "Change \(i)" : "Draft \(i)"
                let revision = store.revision
                let start = DispatchTime.now().uptimeNanoseconds
                let accepted = steer ? store.sendSteer(prompt: prompt) : store.sendRun(prompt: prompt, chat: chat)
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                if steer { steers.append(elapsed) } else { runs.append(elapsed) }
                XCTAssertTrue(accepted)
                XCTAssertEqual(store.questionCommands, questions)
                XCTAssertGreaterThan(store.revision, revision)
                XCTAssertEqual(store.pendingSends.count, runs.count + steers.count)
                let echo = try XCTUnwrap(store.pendingSends.last)
                XCTAssertEqual(echo.text, prompt)
                XCTAssertEqual(echo.messageId, store.lastSubmittedMessageId)
            }
        }
        let sent = try XCTUnwrap(commands.getDeepValue().listValue).dropFirst(startCount)
        XCTAssertEqual(sent.count, 14)
        XCTAssertEqual(Set(store.pendingSends.map(\.messageId)).count, 14)
        XCTAssertEqual(sent.compactMap { $0.mapValue?["kind"]?.stringValue },
                       (0..<7).flatMap { _ in ["run", "steer"] })
        XCTAssertEqual(sent.compactMap { $0.mapValue?["payload"]?.mapValue?["messageId"]?.stringValue },
                       store.pendingSends.map(\.messageId))
        let scan = refresh.sorted()[3], run = runs.sorted()[3], steer = steers.sorted()[3]
        print("Local echo median ns, run \(run), steer \(steer), question refresh \(scan)")
        XCTAssertLessThan(run * 5, scan, "Run should avoid a synchronous scan of earlier commands")
        XCTAssertLessThan(steer * 5, scan, "Steer should avoid a synchronous scan of earlier commands")
    }

    func testSecondAttachmentWriteFailureDoesNotPublishCommandOrRemoveOtherBytes() throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        UploadStash.save(uploadId: "other-send", data: Data([9]))
        let blocked = UploadStash.directory.appendingPathComponent("second.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        let marker = blocked.appendingPathComponent("leave-this-alone")
        try Data([7]).write(to: marker)
        let store = SessionStore(chatId: "image-send", config: config())
        defer { store.stop() }
        let chat = Chat(id: store.chatId, deviceId: "synthetic-mac", title: "Image review", archived: false,
                        cwd: nil, branch: nil, checkoutId: nil, config: nil, lastMessagePreview: nil,
                        lastMessageAt: nil, createdAt: 1, spaceId: nil, lastSeenAt: nil)
        let transfers = [AttachmentTransfer(uploadId: "first", name: "first.png", data: Data([1])),
                         AttachmentTransfer(uploadId: "second", name: "second.png", data: Data([2]))]
        _ = store.sendWithTransfers(prompt: "Review these images", chat: chat, live: false, transfers: transfers)

        XCTAssertEqual(store.doc.getList(id: "commands").len(), 0, "A command must not refer to incomplete staging")
        XCTAssertTrue(store.pendingSends.isEmpty, "The failed staging should not create a pending bubble")
        XCTAssertNil(UploadStash.load(uploadId: "first"), "Roll back the new bytes from this send")
        XCTAssertEqual(UploadStash.load(uploadId: "other-send"), Data([9]))
        XCTAssertEqual(try Data(contentsOf: marker), Data([7]))
    }

    func testRestoredPendingImageSendOnlyShowsOwnUnadoptedMessageOnce() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let seed = SessionStore(chatId: "restore-image-send", config: config())
        UploadStash.save(uploadId: "recoverable", data: Data([1]))
        try addImageRun(to: seed, id: "a", message: "waiting", upload: "recoverable")
        try addImageRun(to: seed, id: "b", message: "waiting", upload: "recoverable")
        try addImageRun(to: seed, id: "c", message: "already-adopted", upload: "recoverable")
        try addImageRun(to: seed, id: "d", message: "from-other-phone", upload: "recoverable", sender: "different-phone")
        try appendEntry(seed, id: "already-adopted", text: "Adopted on the host")
        seed.doc.commit()
        XCTAssertTrue(DocDisk.saveChat2(doc: seed.doc, id: seed.chatId, cursor: 1, verified: true))

        let restored = SessionStore(chatId: seed.chatId, config: config())
        restored.start(holdDial: true)
        defer { restored.stop() }
        await waitForInitialImageProjection(restored)
        XCTAssertEqual(restored.entries.map(\.id), ["already-adopted"])
        XCTAssertEqual(restored.pendingSends.map(\.messageId), ["waiting"])
        XCTAssertTrue(restored.pendingSends.first?.text.contains("Synthetic image prompt") == true)
        XCTAssertTrue(restored.undeliverableSends(now: 50).isEmpty)
    }

    func testRestoredExpiredImageSendCanRetryUsingSavedBytes() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let seed = SessionStore(chatId: "restore-expired-image-send", config: config())
        UploadStash.save(uploadId: "retry-image", data: Data([1]))
        try addImageRun(to: seed, id: "old", message: "try-again", upload: "retry-image", expiresAt: 25)
        seed.doc.commit()
        XCTAssertTrue(DocDisk.saveChat2(doc: seed.doc, id: seed.chatId, cursor: 1, verified: true))

        let restored = SessionStore(chatId: seed.chatId, config: config())
        restored.start(holdDial: true)
        defer { restored.stop() }
        await waitForInitialImageProjection(restored)
        XCTAssertEqual(restored.undeliverableSends(now: 50), ["try-again"])
        restored.retryDelivery()
        XCTAssertEqual(restored.doc.getList(id: "commands").len(), 2, "Retry mints exactly one fresh command")
        XCTAssertTrue(restored.undeliverableSends(now: 50).isEmpty)
        XCTAssertEqual(restored.pendingSends.map(\.messageId), ["try-again"], "Retry must not add a second bubble")
    }

    func testRestoredMissingImageDoesNotRetryWithTheSameBrokenReference() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let seed = SessionStore(chatId: "restore-missing-image-send", config: config())
        try addImageRun(to: seed, id: "old", message: "missing-bytes", upload: "not-stashed", expiresAt: 25)
        seed.doc.commit()
        XCTAssertTrue(DocDisk.saveChat2(doc: seed.doc, id: seed.chatId, cursor: 1, verified: true))

        let restored = SessionStore(chatId: seed.chatId, config: config())
        restored.start(holdDial: true)
        defer { restored.stop() }
        await waitForInitialImageProjection(restored)
        XCTAssertEqual(restored.pendingSends.map(\.messageId), ["missing-bytes"])
        restored.retryDelivery()
        XCTAssertEqual(restored.doc.getList(id: "commands").len(), 1, "An absent image must be reattached, not resent blindly")
    }

    func testRestoredLiveImageShowsRecoveryAfterLedgerRejection() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let seed = SessionStore(chatId: "image-rejected", config: config())
        try addImageRun(to: seed, id: "live", message: "rejected", upload: "missing")
        seed.doc.commit()
        XCTAssertTrue(DocDisk.saveChat2(doc: seed.doc, id: seed.chatId, cursor: 1, verified: true))
        let store = SessionStore(chatId: seed.chatId, config: config())
        store.attachView()
        store.start(holdDial: true)
        defer { store.stop() }
        await waitForInitialImageProjection(store)
        XCTAssertEqual(store.pendingSends.map(\.messageId), ["rejected"])
        XCTAssertNil(store.imageRecovery(now: 50), "A live command can still run")
        let row = try XCTUnwrap(store.doc.getList(id: "commands").get(index: 0)?.asLoroMap())
        try row.insert(key: "status", v: "rejected")
        store.doc.commit()
        store.project()
        await waitForInitialImageProjection(store)
        XCTAssertEqual(store.undeliverableSends(now: 50), ["rejected"])
        XCTAssertEqual(store.imageRecovery(now: 50)?.messageId, "rejected")
    }

    func testRetryUsesCommitReceiptOnlyForItsHost() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let store = SessionStore(chatId: "commit-receipt", config: config(), offline: true)
        defer { store.stop() }
        try addImageRun(to: store, id: "old", message: "committed", upload: "sent", expiresAt: 25)
        store.doc.commit()
        let ref = UploadStash.pendingRef(uploadId: "sent", name: "fixture.png")
        try UploadStash.recordCommit(host: "original-host", ref: ref)
        store.project()
        await waitForInitialImageProjection(store)
        XCTAssertEqual(store.imageRecovery(now: 50)?.refs, [ref], "An unknown host cannot inherit a receipt")
        store.hostDeviceId = "original-host"
        XCTAssertNil(store.imageRecovery(now: 50))
        store.retryDelivery()
        XCTAssertEqual(store.doc.getList(id: "commands").len(), 2)
        XCTAssertEqual(store.pendingSends.map(\.messageId), ["committed"])
    }

    func testRetryCannotUseReceiptForDifferentFileOnSameHost() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let host = "synthetic-host"
        let store = SessionStore(chatId: "receipt-file-name", config: config(), offline: true)
        defer { store.stop() }
        store.hostDeviceId = host
        let upload = "same-upload-id"
        let expectedRef = UploadStash.pendingRef(uploadId: upload, name: "fixture.png")
        let otherRef = UploadStash.pendingRef(uploadId: upload, name: "other.png")
        try UploadStash.recordCommit(host: host, ref: otherRef)
        try addImageRun(to: store, id: "old", message: "needs-correct-file", upload: upload, expiresAt: 25)
        store.doc.commit()
        store.project()
        await waitForInitialImageProjection(store)

        XCTAssertEqual(store.imageRecovery(now: 50)?.refs, [expectedRef])
        store.retryDelivery()
        XCTAssertEqual(store.doc.getList(id: "commands").len(), 1, "A receipt for a different name must not permit replay")
        XCTAssertEqual(store.pendingSends.map(\.messageId), ["needs-correct-file"])
    }

    func testPartialReattachmentKeepsGoodImageAndRecoversAfterStagingRefusal() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let store = SessionStore(chatId: "partial-reattachment", config: config(), offline: true)
        defer { store.stop() }
        let host = "synthetic-host"
        store.hostDeviceId = host
        let goodRef = UploadStash.pendingRef(uploadId: "present", name: "good.png")
        let missingRef = UploadStash.pendingRef(uploadId: "missing", name: "lost.png")
        try UploadStash.recordCommit(host: host, ref: goodRef)
        let prompt = "راجع الصورتين — cafe\u{0301} 🖼️"
        let initial = withAttachments(text: prompt, paths: [goodRef, missingRef])
        let commands = store.doc.getList(id: "commands")
        let row = try commands.pushContainer(child: LoroMap())
        try row.insert(key: "id", v: "old")
        try row.insert(key: "kind", v: "run")
        try row.insert(key: "issuedBy", v: "phone")
        try row.insert(key: "status", v: "expired")
        try row.insert(key: "payload", v: LoroValue.fromJSON([
            "kind": "run", "messageId": "partial",
            "request": ["prompt": initial, "attachments": [goodRef, missingRef]],
        ]))
        store.doc.commit()
        store.project()
        await waitForInitialImageProjection(store)
        let recovery = try XCTUnwrap(store.imageRecovery(now: 50))
        XCTAssertEqual(recovery.refs, [missingRef])

        let existingBytes = Data([42])
        XCTAssertTrue(UploadStash.save(uploadId: "occupied", data: existingBytes))
        let collision = AttachmentTransfer(uploadId: "occupied", name: "replace.png", data: Data([7]))
        XCTAssertThrowsError(try store.recoverImages(recovery, transfers: [collision])) { error in
            XCTAssertEqual(error.localizedDescription, "Couldn't save the replacement images on this iPhone. The message has not been resent.")
        }
        XCTAssertEqual(commands.len(), 1)
        XCTAssertEqual(store.pendingSends.map(\.text), [initial])
        XCTAssertEqual(store.imageRecovery(now: 50)?.refs, [missingRef])
        XCTAssertEqual(UploadStash.load(uploadId: "occupied"), existingBytes)

        let replacement = AttachmentTransfer(uploadId: "replacement", name: "replace.png", data: Data([7]))
        try store.recoverImages(recovery, transfers: [replacement])
        let newRef = UploadStash.pendingRef(uploadId: replacement.uploadId, name: replacement.name)
        let expected = withAttachments(text: prompt, paths: [goodRef, newRef])
        XCTAssertEqual(commands.len(), 2)
        let request = commands.get(index: 1)?.asLoroMap()?.get(key: "payload")?.asValue()?.mapValue?["request"]?.mapValue
        XCTAssertEqual(request?["attachments"]?.listValue?.compactMap(\.stringValue), [goodRef, newRef])
        XCTAssertEqual(request?["prompt"]?.stringValue.map { Array($0.utf8) }, Array(expected.utf8))
        XCTAssertEqual(store.pendingSends.map(\.messageId), ["partial"])
        XCTAssertNil(store.imageRecovery(now: 50))
    }

    func testReplacementKeepsThePromptAndCannotBeSubmittedTwice() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let store = SessionStore(chatId: "reattachment", config: config())
        defer { store.stop() }
        try addImageRun(to: store, id: "old", message: "replace", upload: "missing", expiresAt: 25)
        store.doc.commit()
        store.project()
        await waitForInitialImageProjection(store)
        let recovery = try XCTUnwrap(store.imageRecovery(now: 50))
        XCTAssertThrowsError(try store.recoverImages(recovery, transfers: []))
        XCTAssertEqual(store.doc.getList(id: "commands").len(), 1)
        let transfer = AttachmentTransfer(uploadId: "replacement", name: "new.png", data: Data([7]))
        try store.recoverImages(recovery, transfers: [transfer])
        XCTAssertThrowsError(try store.recoverImages(recovery, transfers: [transfer]))
        let commands = try XCTUnwrap(store.doc.getList(id: "commands").getDeepValue().listValue)
        XCTAssertEqual(commands.count, 2)
        let payload = commands.last?.mapValue?["payload"]?.mapValue
        let newRef = UploadStash.pendingRef(uploadId: "replacement", name: "new.png")
        XCTAssertEqual(payload?["messageId"]?.stringValue, "replace")
        XCTAssertEqual(payload?["request"]?.mapValue?["attachments"]?.listValue?.compactMap(\.stringValue), [newRef])
        let expected = withAttachments(text: "Synthetic image prompt", paths: [newRef])
        XCTAssertEqual(payload?["request"]?.mapValue?["prompt"]?.stringValue, expected)
        XCTAssertEqual(store.pendingSends.map(\.text), [expected])
    }

    func testRetryDoesNotRaceAnEchoAlreadyInTheDocument() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let store = SessionStore(chatId: "late-echo", config: config())
        store.attachView()
        defer { store.stop() }
        UploadStash.save(uploadId: "image", data: Data([1]))
        try addImageRun(to: store, id: "old", message: "landed", upload: "image", expiresAt: 25)
        store.doc.commit()
        store.project()
        await waitForInitialImageProjection(store)
        XCTAssertEqual(store.pendingSends.map(\.messageId), ["landed"])
        try appendEntry(store, id: "landed", text: "Just adopted")
        store.doc.commit()
        store.retryDelivery()
        XCTAssertEqual(store.doc.getList(id: "commands").len(), 1)
        store.project()
        await waitForInitialImageProjection(store)
        XCTAssertTrue(store.pendingSends.isEmpty)
    }

    func testRetryRestoredImageDoesNotResendAnInvisibleTextCommand() async throws {
        let root = isolatedImageSendDirectory()
        defer { cleanImageSendDirectory(root) }
        let store = SessionStore(chatId: "retry-visible-image", config: config(), offline: true)
        defer { store.stop() }
        let text = try store.doc.getList(id: "commands").pushContainer(child: LoroMap())
        try text.insert(key: "id", v: "text-command")
        try text.insert(key: "kind", v: "steer")
        try text.insert(key: "issuedBy", v: "phone")
        try text.insert(key: "status", v: "expired")
        try text.insert(key: "payload", v: LoroValue.fromJSON([
            "kind": "steer", "messageId": "old-text", "prompt": "Unrelated expired text",
        ]))
        let ref = UploadStash.pendingRef(uploadId: "committed-image", name: "fixture.png")
        store.hostDeviceId = "synthetic-host"
        try UploadStash.recordCommit(host: "synthetic-host", ref: ref)
        try addImageRun(to: store, id: "image-command", message: "visible-image", upload: "committed-image", expiresAt: 25)
        store.doc.commit()
        store.project()
        await waitForInitialImageProjection(store)
        XCTAssertEqual(store.pendingSends.map(\.messageId), ["visible-image"])

        store.retryDelivery()
        let commands = try XCTUnwrap(store.doc.getList(id: "commands").getDeepValue().listValue)
        let messageIds = commands.compactMap { $0.mapValue?["payload"]?.mapValue?["messageId"]?.stringValue }
        XCTAssertEqual(messageIds, ["old-text", "visible-image", "visible-image"])
    }

    private func addImageRun(to store: SessionStore, id: String, message: String, upload: String,
                             sender: String = "phone", expiresAt: Int64 = .max) throws {
        let ref = UploadStash.pendingRef(uploadId: upload, name: "fixture.png")
        let row = try store.doc.getList(id: "commands").pushContainer(child: LoroMap())
        try row.insert(key: "id", v: id)
        try row.insert(key: "kind", v: "run")
        try row.insert(key: "issuedBy", v: sender)
        try row.insert(key: "issuedAt", v: Int64(10))
        try row.insert(key: "expiresAt", v: expiresAt)
        try row.insert(key: "status", v: "pending")
        try row.insert(key: "payload", v: LoroValue.fromJSON([
            "kind": "run", "messageId": message,
            "request": ["prompt": withAttachments(text: "Synthetic image prompt", paths: [ref]), "attachments": [ref]],
        ]))
    }

    private func isolatedImageSendDirectory() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        DocDisk.directoryOverride = root
        return root
    }

    private func cleanImageSendDirectory(_ root: URL) {
        DocDisk.directoryOverride = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func waitForInitialImageProjection(_ store: SessionStore) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while store.docIsBusy, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertFalse(store.docIsBusy, "The saved session must finish its initial projection")
    }

    func testCommitNowSavesImmediatelyAndNotifies() {
        var saves = 0
        var callbacks = 0
        let saver = DocSaver(save: {
            saves += 1
            return true
        }, quietDebounceNs: 1_500_000_000, maxDeferralNs: 10_000_000_000)
        saver.onSaved = { callbacks += 1 }
        saver.poke()

        XCTAssertTrue(saver.commitNow())
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(callbacks, 1)
        XCTAssertFalse(saver.isDirty)
    }

    func testFailedCommitStaysDirtyAndLaterFlushNotifies() {
        var shouldSucceed = false
        var callbacks = 0
        let saver = DocSaver { shouldSucceed }
        saver.onSaved = { callbacks += 1 }
        saver.poke()

        XCTAssertFalse(saver.commitNow())
        XCTAssertTrue(saver.isDirty)
        XCTAssertEqual(callbacks, 0)

        shouldSucceed = true
        saver.flush()
        XCTAssertFalse(saver.isDirty)
        XCTAssertEqual(callbacks, 1)
    }

    func testCommitAsyncWritesAndNotifies() async {
        var callbacks = 0
        var written: Data?
        let saver = DocSaver { true }
        saver.onSaved = { callbacks += 1 }
        saver.poke()

        let result = await saver.commitAsync(
            export: { Data([1, 2, 3]) },
            write: { data in
                written = data
                return true
            }
        )

        XCTAssertTrue(result)
        XCTAssertEqual(written, Data([1, 2, 3]))
        XCTAssertFalse(saver.isDirty)
        XCTAssertEqual(callbacks, 1)
    }

    func testCommitAsyncKeepsConsistentStaleExportDirty() async {
        var writes = 0
        let saver = DocSaver { true }
        saver.poke()

        let result = await saver.commitAsync(
            export: {
                DispatchQueue.main.sync {
                    MainActor.assumeIsolated {
                        saver.poke()
                    }
                }
                return Data([4, 5, 6])
            },
            write: { _ in
                writes += 1
                return true
            }
        )

        XCTAssertFalse(result)
        XCTAssertEqual(writes, 1)
        XCTAssertTrue(saver.isDirty)
    }

    func testCommitAsyncRetiresDebounceWhileExporting() async {
        let started = expectation(description: "detached export started")
        let gate = DispatchSemaphore(value: 0)
        var saves = 0
        var wrote = false
        let saver = DocSaver(save: {
            saves += 1
            return true
        }, quietDebounceNs: 1_500_000_000, maxDeferralNs: 10_000_000_000)
        saver.poke()

        let task = Task { @MainActor in
            await saver.commitAsync(
                export: {
                    started.fulfill()
                    gate.wait()
                    return Data([7])
                },
                write: { _ in
                    wrote = true
                    return true
                }
            )
        }

        await fulfillment(of: [started], timeout: 1)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertEqual(saves, 0)
        XCTAssertFalse(wrote)

        gate.signal()
        let result = await task.value
        XCTAssertTrue(result)
        XCTAssertTrue(wrote)
        XCTAssertFalse(saver.isDirty)
    }

    func testRetireTimersLeavesDirtyAndCancelsDebounce() async {
        var saves = 0
        let saver = DocSaver(save: {
            saves += 1
            return true
        }, quietDebounceNs: 1_500_000_000, maxDeferralNs: 10_000_000_000)
        saver.poke()
        saver.retireTimers()

        try? await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertTrue(saver.isDirty)
        XCTAssertEqual(saves, 0)
    }

    func testCommitAsyncRetiresRetryWhileExporting() async {
        let started = expectation(description: "detached export started")
        let gate = DispatchSemaphore(value: 0)
        var saves = 0
        var shouldSucceed = false
        var wrote = false
        let saver = DocSaver(save: {
            saves += 1
            return shouldSucceed
        }, quietDebounceNs: 1_500_000_000, maxDeferralNs: 10_000_000_000)
        saver.poke()
        XCTAssertFalse(saver.commitNow())
        XCTAssertEqual(saves, 1)

        let task = Task { @MainActor in
            await saver.commitAsync(
                export: {
                    started.fulfill()
                    gate.wait()
                    return Data([8])
                },
                write: { _ in
                    wrote = true
                    return true
                }
            )
        }

        await fulfillment(of: [started], timeout: 1)
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertEqual(saves, 1)
        XCTAssertFalse(wrote)

        shouldSucceed = true
        gate.signal()
        let result = await task.value
        XCTAssertTrue(result)
        XCTAssertTrue(wrote)
        XCTAssertFalse(saver.isDirty)
    }

    func testAsyncFlushesRetireBothTimers() async {
        let started = expectation(description: "first detached export started")
        let gate = DispatchSemaphore(value: 0)
        var aSaves = 0
        var bSaves = 0
        var aWrote = false
        var bWrote = false
        let a = DocSaver(save: {
            aSaves += 1
            return true
        }, quietDebounceNs: 1_500_000_000, maxDeferralNs: 10_000_000_000)
        let b = DocSaver(save: {
            bSaves += 1
            return true
        }, quietDebounceNs: 1_500_000_000, maxDeferralNs: 10_000_000_000)
        a.poke()
        b.poke()
        a.retireTimers()
        b.retireTimers()

        let task = Task { @MainActor in
            _ = await a.commitAsync(
                export: {
                    started.fulfill()
                    gate.wait()
                    return Data([9])
                },
                write: { _ in
                    aWrote = true
                    return true
                }
            )
            _ = await b.commitAsync(
                export: { Data([10]) },
                write: { _ in
                    bWrote = true
                    return true
                }
            )
        }

        await fulfillment(of: [started], timeout: 1)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertEqual(aSaves, 0)
        XCTAssertEqual(bSaves, 0)

        gate.signal()
        await task.value
        XCTAssertTrue(aWrote)
        XCTAssertTrue(bWrote)
        XCTAssertFalse(a.isDirty)
        XCTAssertFalse(b.isDirty)
    }

    func testCommitAsyncWritesOlderSnapshotAfterNewPoke() async {
        let started = expectation(description: "detached export started")
        let gate = DispatchSemaphore(value: 0)
        var wrote = false
        let saver = DocSaver(save: { true },
                             quietDebounceNs: 1_500_000_000,
                             maxDeferralNs: 10_000_000_000)
        saver.poke()

        let task = Task { @MainActor in
            await saver.commitAsync(
                export: {
                    started.fulfill()
                    gate.wait()
                    return Data([11])
                },
                write: { _ in
                    wrote = true
                    return true
                }
            )
        }

        await fulfillment(of: [started], timeout: 1)
        saver.poke()
        gate.signal()

        let result = await task.value
        XCTAssertFalse(result)
        XCTAssertTrue(wrote)
        XCTAssertTrue(saver.isDirty)
    }

    func testQuietDebounceCoalescesContinuousPokes() async {
        var saves = 0
        let saver = DocSaver(save: {
            saves += 1
            return true
        }, quietDebounceNs: 300_000_000, maxDeferralNs: 10_000_000_000)

        for _ in 0..<40 {
            saver.poke()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        try? await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertEqual(saves, 1)
    }

    func testMaxDeferralFlushesDuringContinuousPokes() async {
        var saves = 0
        let saver = DocSaver(save: {
            saves += 1
            return true
        }, quietDebounceNs: 5_000_000_000, maxDeferralNs: 400_000_000,
        staleRetryNs: 400_000_000)
        var backgroundFlushes = 0
        saver.background = {
            backgroundFlushes += 1
            saves += 1
            return true
        }

        for _ in 0..<20 {
            saver.poke()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertGreaterThanOrEqual(saves, 1)
        XCTAssertGreaterThanOrEqual(backgroundFlushes, 1)
    }

    func testStaleBackgroundExportRearmsBoundedDeadline() async {
        let started = expectation(description: "deadline export started")
        let gate = DispatchSemaphore(value: 0)
        var exports = 0
        var writes = 0
        var callbacks = 0
        let saver = DocSaver(save: { true },
                             quietDebounceNs: 5_000_000_000,
                             maxDeferralNs: 100_000_000,
                             staleRetryNs: 300_000_000)
        saver.onSaved = { callbacks += 1 }
        saver.background = {
            await saver.commitAsync(
                export: {
                    exports += 1
                    if exports == 1 {
                        started.fulfill()
                        gate.wait()
                    }
                    return Data([UInt8(exports)])
                },
                write: { _ in
                    writes += 1
                    return true
                }
            )
        }

        saver.poke()
        await fulfillment(of: [started], timeout: 1)
        saver.poke()
        gate.signal()
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(writes, 1)
        XCTAssertTrue(saver.isDirty)
        XCTAssertEqual(callbacks, 0)

        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline, writes < 2 {
            saver.poke()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThanOrEqual(writes, 2)
    }

    func testDebounceUsesBackgroundHook() async {
        var saves = 0
        var backgroundFlushes = 0
        let saver = DocSaver(save: {
            saves += 1
            return true
        }, quietDebounceNs: 100_000_000, maxDeferralNs: 10_000_000_000)
        saver.background = {
            backgroundFlushes += 1
            return true
        }

        saver.poke()
        try? await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(saves, 0)
        XCTAssertEqual(backgroundFlushes, 1)
        XCTAssertFalse(saver.isDirty)
    }

    func testSnapshotExporterSerializesExports() async {
        let firstStarted = expectation(description: "first export started")
        let gate = DispatchSemaphore(value: 0)
        var secondStarted = false
        let first = Task {
            await SnapshotExporter.shared.export {
                firstStarted.fulfill()
                gate.wait()
                return Data([1])
            }
        }
        await fulfillment(of: [firstStarted], timeout: 1)
        let second = Task {
            await SnapshotExporter.shared.export {
                secondStarted = true
                return Data([2])
            }
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(secondStarted)

        gate.signal()
        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertEqual(firstResult, Data([1]))
        XCTAssertEqual(secondResult, Data([2]))
        XCTAssertTrue(secondStarted)
    }

    func testRealStoreAsyncFlushPersistsOutbox() async throws {
        let id = "async-flush-\(UUID().uuidString)"
        let url = DocDisk.chat2URL(for: id)
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        let store = SessionStore(chatId: id, config: config())
        defer { store.stop() }
        store.start(holdDial: true)
        let baseline = store.outbox.count

        try store.doc.getMap(id: "test").insert(key: "value", v: "async")
        store.doc.commit()

        for _ in 0..<20 {
            await Task.yield()
            if store.outbox.count > baseline { break }
        }
        XCTAssertEqual(store.outbox.count, baseline + 1)

        await store.flushToDiskAsync()

        let loaded = try XCTUnwrap(DocDisk.loadChat2(into: LoroDoc(), id: id))
        XCTAssertEqual(loaded.outbox.map(\.batchId), store.outbox.map(\.batchId))
    }

    func testLocalCommitIsOnDiskBeforeAdmission() async throws {
        let id = "durable-store-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: DocDisk.chat2URL(for: id)) }
        let store = SessionStore(chatId: id, config: config())
        store.start()
        store.updateRoomGen(2)
        let baseline = Set(store.outbox.map(\.batchId))

        try store.doc.getMap(id: "test").insert(key: "value", v: "durable")
        store.doc.commit()

        var newBatchIDs: Set<String> = []
        for _ in 0..<500 {
            newBatchIDs = Set(store.outbox.map(\.batchId)).subtracting(baseline)
            if !newBatchIDs.isEmpty, newBatchIDs.isSubset(of: store.admittedBatchIDs) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(newBatchIDs.count, 1)
        let loaded = try XCTUnwrap(DocDisk.loadChat2(into: LoroDoc(), id: id))
        XCTAssertTrue(newBatchIDs.isSubset(of: Set(loaded.outbox.map(\.batchId))))
        XCTAssertTrue(newBatchIDs.isSubset(of: store.admittedBatchIDs))
        store.stop()
    }

    func testFailedWriteBlocksAdmissionUntilRetrySucceeds() async throws {
        let id = "durable-retry-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("harness-durable-retry-\(UUID().uuidString)")
        let blocker = root.appendingPathComponent("blocker")
        let destination = blocker.appendingPathComponent("dir")
        let restoredDirectory = root.appendingPathComponent("restored", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("not a directory".utf8).write(to: blocker)
        defer {
            DocDisk.directoryOverride = nil
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: DocDisk.chat2URL(for: id))
        }
        DocDisk.directoryOverride = destination
        XCTAssertFalse(DocDisk.saveChat2(doc: LoroDoc(), id: "probe-\(id)", cursor: 0, verified: false))

        let store = SessionStore(chatId: id, config: config())
        store.start()
        store.updateRoomGen(2)
        let baselineCount = store.outbox.count
        try store.doc.getMap(id: "test").insert(key: "value", v: "retry")
        store.doc.commit()

        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(store.outbox.count, baselineCount + 1)
        XCTAssertTrue(store.admittedBatchIDs.isEmpty)

        DocDisk.directoryOverride = restoredDirectory
        for _ in 0..<35 {
            if !store.admittedBatchIDs.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(store.admittedBatchIDs, Set(store.outbox.map(\.batchId)))
        let loaded = try XCTUnwrap(DocDisk.loadChat2(into: LoroDoc(), id: id))
        XCTAssertEqual(loaded.outbox.map(\.batchId), store.outbox.map(\.batchId))
        store.stop()
    }

    func testStoppedStoreCannotWriteAfterWipe() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("harness-lease-wipe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        DocDisk.directoryOverride = root
        defer {
            DocDisk.directoryOverride = nil
            try? FileManager.default.removeItem(at: root)
        }

        let gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "blocking export started")
        let blocker = Task {
            await SnapshotExporter.shared.export {
                started.fulfill()
                gate.wait()
                return Data([0])
            }
        }
        await fulfillment(of: [started], timeout: 1)

        let id = "lease-wipe-\(UUID().uuidString)"
        let store = SessionStore(chatId: id, config: config())
        store.start(holdDial: true)
        try appendEntry(store, id: "first", text: "dirty")
        store.doc.commit()
        for _ in 0..<20 {
            await Task.yield()
            if store.outbox.count == 1 { break }
        }
        store.stop()
        DocDisk.wipeAll()
        gate.signal()
        _ = await blocker.value
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: DocDisk.chat2URL(for: id).path))
    }

    func testStoppedStoreWritesAfterDeallocation() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("harness-lease-deallocated-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let blockerFile = root.appendingPathComponent("blocker")
        let failingDirectory = blockerFile.appendingPathComponent("dir")
        try Data("not a directory".utf8).write(to: blockerFile)
        DocDisk.directoryOverride = failingDirectory
        defer {
            DocDisk.directoryOverride = nil
            try? FileManager.default.removeItem(at: root)
        }

        let gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "blocking export started")
        let exportBlocker = Task {
            await SnapshotExporter.shared.export {
                started.fulfill()
                gate.wait()
                return Data([0])
            }
        }
        await fulfillment(of: [started], timeout: 1)

        let id = "lease-deallocated-\(UUID().uuidString)"
        var batchID = ""
        weak var weakStore: SessionStore?
        do {
            let store = SessionStore(chatId: id, config: config())
            weakStore = store
            store.start(holdDial: true)
            try appendEntry(store, id: "deallocated", text: "deallocated")
            store.doc.commit()
            for _ in 0..<20 {
                await Task.yield()
                if store.outbox.count == 1 { break }
            }
            batchID = try XCTUnwrap(store.outbox.first?.batchId)
            store.stop()
        }
        XCTAssertNil(weakStore)

        DocDisk.directoryOverride = root
        gate.signal()
        _ = await exportBlocker.value
        try await Task.sleep(for: .milliseconds(100))

        let loaded = try XCTUnwrap(DocDisk.loadChat2(into: LoroDoc(), id: id))
        XCTAssertEqual(loaded.outbox.map(\.batchId), [batchID])
    }

    func testReplacementStoreWinsOverStoppedStoreExport() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("harness-lease-replacement-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let blockerFile = root.appendingPathComponent("blocker")
        let destination = blockerFile.appendingPathComponent("dir")
        try Data("not a directory".utf8).write(to: blockerFile)
        DocDisk.directoryOverride = destination
        defer {
            DocDisk.directoryOverride = nil
            try? FileManager.default.removeItem(at: root)
        }

        let gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "blocking export started")
        let exportBlocker = Task {
            await SnapshotExporter.shared.export {
                started.fulfill()
                gate.wait()
                return Data([0])
            }
        }
        await fulfillment(of: [started], timeout: 1)

        let id = "lease-replacement-\(UUID().uuidString)"
        let old = SessionStore(chatId: id, config: config())
        old.start(holdDial: true)
        try appendEntry(old, id: "old", text: "old")
        old.doc.commit()
        for _ in 0..<20 {
            await Task.yield()
            if old.outbox.count == 1 { break }
        }
        old.stop()

        DocDisk.directoryOverride = root
        let replacement = SessionStore(chatId: id, config: config())
        replacement.start(holdDial: true)
        try appendEntry(replacement, id: "new", text: "new")
        replacement.doc.commit()
        for _ in 0..<20 {
            await Task.yield()
            if replacement.outbox.count == 1 { break }
        }
        XCTAssertEqual(replacement.outbox.count, 1)
        replacement.flushToDisk()

        gate.signal()
        _ = await exportBlocker.value
        try await Task.sleep(for: .milliseconds(100))
        let loaded = try XCTUnwrap(DocDisk.loadChat2(into: LoroDoc(), id: id))
        XCTAssertEqual(loaded.outbox.map(\.batchId), replacement.outbox.map(\.batchId))
        replacement.stop()
    }

    func testDetachedProjectionRetainsTrailingUpdate() async throws {
        let id = "projection-trailing-\(UUID().uuidString)"
        let store = SessionStore(chatId: id, config: config())
        try appendEntry(store, id: "first", text: "first")
        store.doc.commit()
        store.start(holdDial: true)
        for _ in 0..<50 where !store.entries.contains(where: { $0.id == "first" }) {
            await Task.yield()
        }
        try appendEntry(store, id: "second", text: "second")
        store.doc.commit()
        store.project()
        try await Task.sleep(for: .milliseconds(1_300))
        XCTAssertTrue(store.entries.contains { entry in
            entry.id == "second"
        })
        store.stop()
    }
}
