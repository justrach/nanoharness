// Runs the rules the SwiftUI and Compose apps must share against the JSON in apps/parity.
// The Android app runs the same files in ParityTest.kt: the expected values are what this
// app does, so a change on either side that moves them fails a test on the other.

import Loro
import XCTest
@testable import Harness

@MainActor
final class ParityTests: XCTestCase {
    // MARK: Fixtures

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()  // apps/ios
        .deletingLastPathComponent().deletingLastPathComponent()  // repo root

    private static var parity: URL { root.appendingPathComponent("apps/parity") }

    private func load(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.parity.appendingPathComponent(path))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], path)
    }

    private func rows(_ object: [String: Any], _ key: String) throws -> [[String: Any]] {
        try XCTUnwrap(object[key] as? [[String: Any]], key)
    }

    private func strings(_ value: Any?) -> [String] { (value as? [String]) ?? [] }

    private func optionalString(_ value: Any?) -> String? { value as? String }

    func testPairingLinks() throws {
        let cases = try load("vectors/pairing-links.json")
        for row in try rows(cases, "links") {
            let url = try XCTUnwrap(URL(string: try XCTUnwrap(row["url"] as? String)))
            let link = try XCTUnwrap(DirectControlPairingLink(url: url), url.absoluteString)
            XCTAssertEqual(link.hostId, row["host"] as? String)
            XCTAssertEqual(link.pairingId, row["invite"] as? String)
        }
        var invalid = strings(cases["invalidUrls"])
        for id in strings(cases["invalidIds"]) {
            invalid += ["harness://pair?host=\(id)&invite=one", "harness://pair?host=fixture&invite=\(id)"]
        }
        for text in invalid {
            let url = try XCTUnwrap(URL(string: text))
            XCTAssertNil(DirectControlPairingLink(url: url), text)
        }
    }

    func testPairingLinkResolvesOnlyTheNamedWorkspaceHost() throws {
        let link = try XCTUnwrap(DirectControlPairingLink(url: URL(string: "harness://pair?host=fixture&invite=one")!))
        let other = DeviceRow(id: "Fixture", name: "fixture", platform: "macos")
        let phone = DeviceRow(id: "fixture", name: "Phone", platform: "ios")
        let host = DeviceRow(id: "fixture", name: "Studio", platform: "linux")
        XCTAssertNil(link.host(in: []))
        XCTAssertNil(link.host(in: [other, phone]))
        XCTAssertEqual(link.host(in: [other, host])?.id, host.id)
    }

    func testStreamedWordReadability() throws {
        struct Sample: Decodable { let elapsedMs, minimumAlpha: Double }
        struct Arrival: Decodable {
            let word: String
            let samples: [Sample]
        }
        let data = try Data(contentsOf: Self.parity.appendingPathComponent("vectors/chat-arrival.json"))
        let arrival = try JSONDecoder().decode(Arrival.self, from: data)
        var now: Double = 0
        let veil = RowVeil(clock: { now })
        var previous: Double = 0
        for sample in arrival.samples {
            now = sample.elapsedMs
            // Reconfigure with the same text each frame, including after it settles.
            veil.noteLength(arrival.word.count)
            let segments = veil.segments(totalLength: arrival.word.count)
            XCTAssertEqual(segments.map(\.range), [0..<arrival.word.count])
            let alpha = try XCTUnwrap(segments.first).alpha
            XCTAssertGreaterThanOrEqual(alpha, max(previous, sample.minimumAlpha), "\(now) ms")
            XCTAssertLessThanOrEqual(alpha, 1)
            if now == 0 { XCTAssertLessThan(alpha, 1) }
            if sample.minimumAlpha == 1 { XCTAssertFalse(veil.isFading) }
            previous = alpha
        }
    }

    // MARK: Illustration motion

    func testArtMotionPlaysOnceUnlessReduced() throws {
        struct Sample: Decodable {
            let elapsed: Double
            let reduced: Bool
            let frame: Int?
        }
        struct Cases: Decodable { let samples: [Sample] }
        let data = try Data(contentsOf: Self.parity.appendingPathComponent("vectors/art-motion.json"))
        for row in try JSONDecoder().decode(Cases.self, from: data).samples {
            XCTAssertEqual(ArtMotion.frame(at: row.elapsed, reduced: row.reduced), row.frame, "\(row)")
        }
    }

    func testArtMotionIgnoresNonfiniteTimes() {
        for elapsed in [Double.nan, .infinity, -.infinity] {
            XCTAssertNil(ArtMotion.frame(at: elapsed, reduced: false))
        }
    }

    // MARK: Message queue (pure rules)

    func testTheImageOnlyTextMatches() throws {
        let queue = try load("vectors/message-queue.json")
        XCTAssertEqual(attachmentOnlyText, queue["attachmentOnlyText"] as? String)
    }

    func testActionsCarryTheSameHostMethodsAndLabels() throws {
        let actions = try XCTUnwrap(try load("vectors/message-queue.json")["actions"] as? [String: [String: String]])
        XCTAssertEqual(QueueAction.sendNow.method, actions["sendNow"]?["method"])
        XCTAssertEqual(QueueAction.sendNow.label, actions["sendNow"]?["label"])
        XCTAssertEqual(QueueAction.remove.method, actions["remove"]?["method"])
        XCTAssertEqual(QueueAction.remove.label, actions["remove"]?["label"])
    }

    func testLabelOneLineAndNeighbour() throws {
        let queue = try load("vectors/message-queue.json")
        for c in try rows(queue, "label") {
            XCTAssertEqual(MessageQueue.label(c["count"] as! Int), optionalString(c["expect"]), "\(c)")
        }
        for c in try rows(queue, "oneLine") {
            XCTAssertEqual(MessageQueue.oneLine(c["text"] as! String), c["expect"] as? String, "\(c)")
        }
        for c in try rows(queue, "neighbour") {
            let got = MessageQueue.neighbour(of: c["from"] as! Int, direction: c["direction"] as! Int, count: c["count"] as! Int)
            XCTAssertEqual(got, c["expect"] as? Int, "\(c)")
        }
    }

    func testEditedAndVisibleText() throws {
        let queue = try load("vectors/message-queue.json")
        for c in try rows(queue, "editedText") {
            XCTAssertEqual(MessageQueue.editedText(c["text"] as! String, hasAttachments: c["hasAttachments"] as! Bool),
                           optionalString(c["expect"]), "\(c)")
        }
        for c in try rows(queue, "visibleText") {
            XCTAssertEqual(MessageQueue.visibleText(c["text"] as! String, attachments: strings(c["attachments"])),
                           c["expect"] as? String, "\(c)")
        }
    }

    private func gate(_ kind: Any?) -> QueueDeliveryGate? {
        switch kind as? String {
        case "reviewRequired": return .reviewRequired(ownerDeviceId: "mac")
        case "editing": return .editing(ownerDeviceId: "mac", expiresAtMs: 60_000)
        default: return nil
        }
    }

    private func action(_ name: Any?) -> QueueAction { (name as? String) == "remove" ? .remove : .sendNow }

    private func reply(_ value: [String: Any]) -> QueueActionReply {
        QueueActionReply(sent: value["sent"] as? Bool, removed: value["removed"] as? Bool)
    }

    func testPrimaryActionAndAcknowledgement() throws {
        let queue = try load("vectors/message-queue.json")
        for c in try rows(queue, "primaryAction") {
            var item = QueuedMessage(id: "q", text: "hello")
            item.attachments = strings(c["attachments"])
            item.deliveryGate = gate(c["gate"])
            let got = MessageQueue.primaryAction(for: item, supportsActions: c["supportsActions"] as! Bool, pending: c["pending"] as! Bool)
            XCTAssertEqual(got, (c["expect"] as? String).map { action($0) }, "\(c)")
        }
        for c in try rows(queue, "acknowledged") {
            XCTAssertEqual(reply(c["reply"] as! [String: Any]).acknowledged(action(c["action"])), c["expect"] as? Bool, "\(c)")
        }
    }

    func testComposerEditRules() throws {
        let queue = try load("vectors/message-queue.json")
        for c in try rows(queue, "composerEdit") {
            let lease = QueueEditLease(rowId: "row", leaseId: "lease", text: c["leaseText"] as! String,
                                       baseTextHash: "hash", expiresAtMs: 60_000)
            let edit = QueueComposerEdit(lease: lease, originalDraft: "draft", hasAttachments: c["hasAttachments"] as! Bool)
            XCTAssertEqual(edit.textToCommit(c["commit"] as! String), optionalString(c["expect"]), "\(c["name"] ?? "")")
        }
        let results: [String: QueueEditFinishResult] = [
            "missing": .missing, "lost": .lost, "finished": .finished, "conflict": .conflict, "unavailable": .unavailable,
        ]
        for c in try rows(queue, "editResults") {
            let lease = QueueEditLease(rowId: "row", leaseId: "lease", text: "queued", baseTextHash: "hash", expiresAtMs: 1)
            var edit = QueueComposerEdit(lease: lease, originalDraft: "draft", hasAttachments: false)
            for name in strings(c["results"]) { edit.receive(try XCTUnwrap(results[name])) }
            XCTAssertEqual(edit.terminal, c["terminal"] as? Bool, "\(c)")
        }
    }

    // MARK: Message queue (the store)

    private func store() -> SessionStore {
        SessionStore(chatId: "chat-1", config: AppConfig(
            edgeURL: URL(string: "https://example.test")!,
            mode: .dev, userId: "u1", orgId: "o1",
            deviceId: "ios-test", deviceName: "Dan’s iPhone",
            devBearer: "cmt_dev_test"))
    }

    private func texts(_ store: SessionStore) -> [String] { store.queue.map(\.text) }

    private func id(of text: String, in store: SessionStore) throws -> String {
        try XCTUnwrap(store.queue.first { $0.text == text }?.id, text)
    }

    func testEnqueueRules() throws {
        let spec = try XCTUnwrap(try load("vectors/message-queue.json")["enqueue"] as? [String: Any])
        let store = store()
        for row in try rows(spec, "rows") {
            let accepted = store.enqueueMessage(text: row["text"] as! String, attachments: strings(row["attachments"])) != nil
            XCTAssertEqual(accepted, row["expectAccepted"] as? Bool, "\(row)")
        }
        XCTAssertEqual(texts(store), strings(spec["expectTexts"]))
        XCTAssertTrue(store.queue.allSatisfy { $0.holdForTurnEnd == (spec["expectHoldForTurnEnd"] as? Bool) })
    }

    func testMoveRules() throws {
        let spec = try XCTUnwrap(try load("vectors/message-queue.json")["moves"] as? [String: Any])
        let store = store()
        for text in strings(spec["texts"]) { store.enqueueMessage(text: text) }
        for step in try rows(spec, "steps") {
            let rowId = try id(of: step["row"] as! String, in: store)
            if (step["op"] as? String) == "by" {
                store.moveQueued(id: rowId, by: step["by"] as! Int)
            } else {
                store.moveQueued(id: rowId, to: step["to"] as! Int)
            }
            XCTAssertEqual(texts(store), strings(step["expect"]), "\(step)")
        }
    }

    private final class Calls { var invoked = false }

    func testHostActionRules() async throws {
        let queue = try load("vectors/message-queue.json")
        for scenario in try rows(queue, "actionScenarios") {
            let name = scenario["name"] as? String ?? ""
            let store = store()
            for text in strings(scenario["texts"]) { store.enqueueMessage(text: text) }
            let target = try id(of: scenario["target"] as! String, in: store)
            if let kind = scenario["gate"] as? String {
                let map = try XCTUnwrap(store.doc.getMovableList(id: "queue").get(index: 0)?.asLoroMap())
                try map.insert(key: "deliveryGate", v: LoroValue.fromJSON([
                    "kind": kind, "ownerDeviceId": "mac", "expiresAtMs": Int64(60_000),
                ]))
                store.doc.commit()
                store.refreshQueue()
            }
            let calls = Calls()
            let throwing = (scenario["reply"] as? String) == "throw"
            let canned = (scenario["reply"] as? [String: Any]).map(reply)
            let ok = await store.performQueueAction(id: target, action: action(scenario["action"])) { _, _ in
                calls.invoked = true
                if throwing { throw RelayError.hostOffline }
                return canned ?? QueueActionReply()
            }
            XCTAssertEqual(ok, scenario["expectOk"] as? Bool, name)
            XCTAssertEqual(texts(store), strings(scenario["expectTexts"]), name)
            XCTAssertEqual(store.queueActionError, optionalString(scenario["expectError"]), name)
            if let expectCalled = scenario["expectCalled"] as? Bool { XCTAssertEqual(calls.invoked, expectCalled, name) }
            XCTAssertTrue(store.queueActionsPending.isEmpty, name)
        }
    }

    func testAnInFlightActionBlocksCompetingOnes() async throws {
        let spec = try XCTUnwrap(try load("vectors/message-queue.json")["inFlight"] as? [String: Any])
        let store = store()
        for text in strings(spec["texts"]) { store.enqueueMessage(text: text) }
        let target = try id(of: spec["target"] as! String, in: store)
        let before = texts(store)
        let ok = await store.performQueueAction(id: target, action: .remove) { method, _ in
            XCTAssertEqual(method, spec["expectMethod"] as? String)
            XCTAssertEqual(self.texts(store), self.strings(spec["expectTextsDuringCall"]))
            XCTAssertEqual(store.queueActionsPending.contains(target), spec["expectPendingDuringCall"] as? Bool)
            store.moveQueued(id: target, to: 1)
            XCTAssertEqual(self.texts(store), before, "a row with an action in flight must not move")
            let competing = await store.performQueueAction(id: target, action: .sendNow) { _, _ in
                XCTFail("an in-flight action must prevent a competing one")
                return QueueActionReply(sent: true)
            }
            XCTAssertFalse(competing)
            return QueueActionReply(removed: true)
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(texts(store), strings(spec["expectTextsAfter"]))
    }

    // MARK: Account deletion

    func testAccountDeletionAnswers() throws {
        let vectors = try load("vectors/account-deletion.json")
        for c in try rows(vectors, "cases") {
            let name = c["name"] as? String ?? ""
            let outcome = AccountDeletion(status: c["status"] as! Int, data: Data((c["body"] as! String).utf8))
            let expect = try XCTUnwrap(c["expect"] as? [String: Any], name)
            switch outcome {
            case .deleted:
                XCTAssertEqual(expect["kind"] as? String, "deleted", name)
            case .refused(let message, let tokens):
                XCTAssertEqual(expect["kind"] as? String, "refused", name)
                XCTAssertEqual(message, expect["message"] as? String, name)
                let expected = expect["tokens"] as? [String: String]
                XCTAssertEqual(tokens?.accessToken, expected?["accessToken"], name)
                XCTAssertEqual(tokens?.refreshToken, expected?["refreshToken"], name)
            }
        }
    }

    // MARK: Home grouping

    private func chat(_ id: String, space: String?, device: String) -> Chat {
        Chat(id: id, deviceId: device, title: id, archived: false, cwd: nil, branch: nil,
             checkoutId: nil, config: nil, lastMessagePreview: nil, lastMessageAt: nil,
             createdAt: 0, spaceId: space, lastSeenAt: nil)
    }

    func testHomeGroupingMatches() throws {
        let vectors = try load("vectors/home-grouping.json")
        let chats = try rows(vectors, "chats").map {
            chat($0["id"] as! String, space: $0["spaceId"] as? String, device: $0["deviceId"] as! String)
        }
        for c in try rows(vectors, "cases") {
            let name = c["name"] as? String ?? ""
            let by = HomeGroupBy(rawValue: c["by"] as! String)!
            let groups = HomeGrouping.groups(chats, by: by, pinned: Set(strings(c["pinned"])))
            let got: [[String: Any]] = groups.map { group in
                let kind: String
                switch group.kind {
                case .all: kind = "all"
                case .pinned: kind = "pinned"
                case .project: kind = "project"
                case .device: kind = "device"
                case .status: kind = "status"
                }
                return ["id": group.id, "kind": kind, "chats": group.chats.map(\.id)]
            }
            let expected = try rows(c, "expect")
            XCTAssertEqual(got.map { $0["id"] as! String }, expected.map { $0["id"] as! String }, name)
            XCTAssertEqual(got.map { $0["kind"] as! String }, expected.map { $0["kind"] as! String }, name)
            XCTAssertEqual(got.map { $0["chats"] as! [String] }, expected.map { strings($0["chats"]) }, name)
        }
    }

    // MARK: UX contract

    private func sources(under directory: String, ext: String) throws -> String {
        let base = Self.root.appendingPathComponent(directory)
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
        var text = ""
        for case let url as URL in walker where url.pathExtension == ext {
            text += (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        return text
    }

    func testEveryContractStringIsInTheSwiftSource() throws {
        let contract = try load("ux-contract.json")
        let source = try sources(under: "apps/ios/Harness", ext: "swift")
        let groups = try XCTUnwrap(contract["strings"] as? [String: [String]])
        for (group, list) in groups {
            for value in list {
                XCTAssertTrue(source.contains("\"\(value)\""), "\(group): \"\(value)\" is missing from the SwiftUI app")
            }
        }
    }

    func testTheQueuePanelIsLaidOutWithTheContractNumbers() throws {
        let layout = try XCTUnwrap(try load("ux-contract.json")["queuePanelLayout"] as? [String: Any])
        let file = try XCTUnwrap(layout["swiftSource"] as? String)
        let source = try String(contentsOf: Self.root.appendingPathComponent(file), encoding: .utf8)
        let row = layout["rowHeightDp"] as! Int, gap = layout["rowGapDp"] as! Int
        let visible = layout["maxVisibleRows"] as! Int, control = layout["controlSizeDp"] as! Int
        let pad = layout["horizontalPaddingDp"] as! Int
        for snippet in [
            "CGFloat(min(queue.count, \(visible))) * \(row) + CGFloat(max(0, min(queue.count, \(visible)) - 1)) * \(gap)",
            ".frame(width: \(control), height: \(control))",
            ".padding(.horizontal, \(pad))",
        ] {
            XCTAssertTrue(source.contains(snippet), "QueuePanelView no longer contains `\(snippet)`")
        }
    }

    // MARK: Performance monitor

    func testTheMonitorTimesTheSameOperationsAgainstTheSameBudgets() throws {
        let spans = try XCTUnwrap(try load("perf-contract.json")["spans"] as? [String: Double])
        XCTAssertEqual(spans, PerfSpan.budgetsMs)
    }

    private func stats() throws -> [String: Any] { try load("vectors/perf-stats.json") }

    func testTheBucketBoundsAndMetricNamesAreTheSharedOnes() throws {
        let v = try stats()
        XCTAssertEqual(v["bucketsMs"] as? [Double], PerfHistograms.bucketsMs)
        XCTAssertEqual(v["metricOrder"] as? [String], PerfMetric.order)
        XCTAssertEqual(v["schema"] as? String, PerfStatsBatch.schema)
        XCTAssertEqual(v["maxSampleMs"] as? Double, PerfHistograms.maxSampleMs)
        XCTAssertEqual(v["maxDeviceLength"] as? Int, PerfStatsBatch.maxDeviceLength)
        XCTAssertEqual(v["maxVersionLength"] as? Int, PerfStatsBatch.maxVersionLength)
        XCTAssertEqual(v["maxWindowMs"] as? Int, PerfHistograms.maxWindowMs)
        let hz = try XCTUnwrap(v["refreshHz"] as? [String: Int])
        XCTAssertEqual(hz["min"], PerfStatsBatch.refreshHzRange.lowerBound)
        XCTAssertEqual(hz["max"], PerfStatsBatch.refreshHzRange.upperBound)
        XCTAssertEqual(v["minIntervalMs"] as? Int, PerfUploader.minIntervalMs)
        XCTAssertEqual(v["iosSharingDefault"] as? Bool, PerfSharing.defaultEnabled)
        XCTAssertEqual(v["endpoint"] as? String, PerfSharing.endpoint)
        XCTAssertTrue(PerfTransport.isAllowed(try XCTUnwrap(v["endpoint"] as? String)))
        let wire = try XCTUnwrap(try load("perf-contract.json")["wire"] as? [String: String])
        XCTAssertEqual(wire, PerfMetric.forSpan)
    }

    private func meta(_ i: [String: Any]) -> PerfBatchMeta {
        PerfBatchMeta(installId: i["installId"] as! String, os: i["os"] as! String, arch: i["arch"] as! String,
                      appVersion: i["appVersion"] as! String, osVersion: i["osVersion"] as! String,
                      device: i["device"] as! String, refreshHz: i["refreshHz"] as! Int)
    }

    func testABatchIsBuiltTheSameWayOnBothApps() throws {
        for c in try rows(try stats(), "batches") {
            let i = try XCTUnwrap(c["input"] as? [String: Any])
            let clock = Box(i["windowStartMs"] as! Int)
            let histograms = PerfHistograms(now: { clock.value })
            let samples = try XCTUnwrap(i["samples"] as? [String: [Double]])
            for (name, xs) in samples { for x in xs { histograms.add(name, ms: x) } }
            clock.value = i["windowEndMs"] as! Int
            let window = histograms.take() ?? PerfWindow(startMs: i["windowStartMs"] as! Int, endMs: clock.value, metrics: [])
            let json = PerfStatsBatch(meta: meta(i), window: window).json()
            let expected = try XCTUnwrap(c["expect"] as? [String: Any])
            XCTAssertTrue((expected as NSDictionary).isEqual(json), "\(c["name"] ?? "")\nexpected \(expected)\ngot \(json)")
        }
    }

    func testTheUploaderSendsWhenTheSharedRulesSay() async throws {
        for c in try rows(try stats(), "uploader") {
            let config = try XCTUnwrap(c["config"] as? [String: Any])
            let clock = Box(0), status = Box(204), posts = Box(0)
            let enabled = config["enabled"] as! Bool
            let histograms = PerfHistograms(now: { clock.value })
            let uploader = PerfUploader(endpoint: config["endpoint"] as? String, enabled: { enabled }, source: histograms,
                                        now: { clock.value }, post: { _, _ in posts.value += 1; return status.value })
            let meta = PerfBatchMeta(installId: "id", os: "ios", arch: "aarch64", appVersion: "1", osVersion: "27",
                                     device: "iPhone", refreshHz: 120)
            for step in try rows(c, "steps") {
                clock.value = step["atMs"] as! Int
                status.value = step["status"] as! Int
                for _ in 0..<(step["addSamples"] as! Int) { histograms.add(PerfMetric.appLaunch, ms: 5) }
                let before = posts.value
                let sent = await uploader.flush(meta: meta)
                let label = "\(c["name"] ?? "") at \(clock.value)ms"
                XCTAssertEqual(sent, step["expectSent"] as? Bool, label)
                XCTAssertEqual(posts.value > before, step["expectPosted"] as? Bool, "\(label): posted")
                XCTAssertEqual(histograms.pendingSamples, step["expectPending"] as? Int, "\(label): samples held")
            }
        }
    }

    func testBackgroundWorkHoldsBackWhenTheDeviceIsHotOrSavingPower() throws {
        for c in try rows(try stats(), "deviceCalm") {
            XCTAssertEqual(PerfPolicy.deviceIsCalm(lowPower: c["lowPower"] as! Bool, thermal: c["thermal"] as! String),
                           c["expect"] as? Bool, "\(c)")
        }
    }

    // MARK: Bring in your agent

    private func deviceAgents(_ d: [String: Any]) -> DeviceAgents {
        let agents = (d["agents"] as! [[String: Any]]).map { a in
            AgentDescriptor(id: a["id"] as! String, installed: a["installed"] as? Bool ?? true,
                            canInstall: a["canInstall"] as? Bool ?? false, enabled: a["enabled"] as? Bool)
        }
        return DeviceAgents(id: d["id"] as! String, name: d["name"] as! String, online: d["online"] as! Bool, agents: agents)
    }

    func testTheChatModeRulesMatch() throws {
        let v = try load("vectors/chat-mode.json")
        XCTAssertEqual(v["harness"] as? String, ChatMode.harness)
        XCTAssertEqual(v["unavailableNote"] as? String, ChatMode.unavailableNote)
        let tiers = try rows(v, "tiers")
        XCTAssertEqual(tiers.map { $0["id"] as? String }, ChatMode.tiers.map(\.id))
        XCTAssertEqual(tiers.map { $0["fallbackId"] as? String }, ChatMode.tiers.map(\.fallbackId))
        XCTAssertEqual(tiers.map { $0["label"] as? String }, ChatMode.tiers.map(\.label))
        XCTAssertEqual(tiers.map { $0["note"] as? String }, ChatMode.tiers.map(\.note))
        XCTAssertEqual(tiers.map { $0["footerNote"] as? String }, ChatMode.tiers.map(\.footerNote))
        for c in try rows(v, "cases") {
            let name = "\(c["name"] ?? "")"
            let catalog = (c["catalog"] as! [String]).map {
                ModelInfo(id: $0, label: $0, description: nil, reasoningLevels: [])
            }
            let live = c["catalogLive"] as! Bool
            let harnesses = (c["harnesses"] as? [String])?.map { HarnessInfo(id: $0, label: $0) }
            let expected = try XCTUnwrap(c["expect"] as? [String: Any])
            XCTAssertEqual(ChatMode.models(from: catalog).map { [$0.id, $0.label] },
                           expected["offered"] as? [[String]], name)
            XCTAssertEqual(ChatMode.availability(catalog: catalog, liveHarnesses: harnesses,
                                                 liveModels: live ? catalog : nil).rawValue,
                           expected["availability"] as? String, name)
            XCTAssertEqual(ChatMode.selectedModel(storedId: c["stored"] as! String, catalog: catalog,
                                                  loading: false).id,
                           expected["selected"] as? String, name)
        }
        for n in try rows(v, "notes") {
            XCTAssertEqual(ChatMode.note(for: n["model"] as? String), n["note"] as? String,
                           "\(n["model"] ?? "nil")")
        }
    }

    func testTheComposerStopGuardMatches() throws {
        let v = try load("vectors/composer-stop.json")
        XCTAssertEqual((v["graceMs"] as? NSNumber)?.int64Value, StopGuard.graceMs)
        for c in try rows(v, "cases") {
            let closed = (c["questionClosedAtMs"] as? NSNumber)?.int64Value
            XCTAssertEqual(StopGuard.allows(nowMs: (c["nowMs"] as! NSNumber).int64Value, questionClosedAtMs: closed),
                           c["allowed"] as? Bool, "\(c["name"] ?? "")")
        }
    }

    func testTheAgentReadinessRulesMatch() throws {
        let v = try load("vectors/agent-readiness.json")
        XCTAssertEqual(v["agents"] as? [String], OnboardingAgent.all.map(\.id))
        XCTAssertEqual(v["downloadUrl"] as? String, AgentReadiness.downloadURL)
        for c in try rows(v, "cases") {
            let devices = (c["devices"] as! [[String: Any]]).map(deviceAgents)
            let report = AgentReadiness.evaluate(devices)
            let expected = try XCTUnwrap(c["expect"] as? [String: Any])
            let name = "\(c["name"] ?? "")"
            XCTAssertEqual(report.state.rawValue, expected["state"] as? String, name)
            let rows = try XCTUnwrap(expected["agents"] as? [[String: Any]])
            XCTAssertEqual(report.rows.map(\.agent.id), rows.map { $0["id"] as! String }, name)
            XCTAssertEqual(report.rows.map(\.status.wireName), rows.map { $0["status"] as! String }, name)
            XCTAssertEqual(report.rows.map(\.deviceIds), rows.map { $0["devices"] as! [String] }, name)
        }
    }

    /// Test double for a value the uploader's `@Sendable` closures read while the test moves it on.
    private final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    func testOnlyHttpsOrLoopbackIsAnAllowedEndpoint() {
        XCTAssertTrue(PerfTransport.isAllowed("https://example.invalid/perf"))
        XCTAssertTrue(PerfTransport.isAllowed("http://127.0.0.1:8080/perf"))
        XCTAssertFalse(PerfTransport.isAllowed("http://example.invalid/perf"))
        XCTAssertFalse(PerfTransport.isAllowed("ftp://example.invalid/perf"))
        XCTAssertFalse(PerfTransport.isAllowed("not a url"))
    }

    func testThePerformancePageUsesTheContractStrings() throws {
        let contract = try load("perf-contract.json")
        var strings = try XCTUnwrap(contract["strings"] as? [String: String])
        strings.merge(contract["iosStrings"] as? [String: String] ?? [:]) { _, ios in ios }
        let source = try sources(under: "apps/ios/Harness", ext: "swift")
        for value in strings.values {
            XCTAssertTrue(source.contains("\"\(value)\""), "\(value) is missing from the SwiftUI app")
        }
    }

    // MARK: Run errors (the desktop runs the same cases in harness-proto `run_errors`)

    /// The engine runs the same cases (`localhost_view::url_rule`).
    func testLocalhostPagesOpenTheSameAddressesAsTheEngine() throws {
        let cases = try rows(load("vectors/localhost-pages.json"), "cases")
        XCTAssertGreaterThan(cases.count, 10)
        for c in cases {
            let input = try XCTUnwrap(c["input"] as? String)
            XCTAssertEqual(LocalhostPages.pageURL(input), c["opens"] as? String, input)
        }
    }

    func testRunErrorsReadTheSameAsTheDesktop() throws {
        let v = try load("vectors/run-errors.json")
        let closures = try rows(v, "connectionClosed")
        XCTAssertFalse(closures.isEmpty)
        for row in closures {
            let message = try XCTUnwrap(row["message"] as? String)
            let expected = try XCTUnwrap(row["expect"] as? Bool)
            XCTAssertEqual(RunErrors.connectionClosed(message), expected, message)
        }
        let labels = try XCTUnwrap(v["labels"] as? [String: String])
        let actionLabels = try XCTUnwrap(v["actionLabels"] as? [String: String])
        let cases = try rows(v, "cases")
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let message = try XCTUnwrap(c["message"] as? String)
            let problem = RunErrors.providerProblem(message)
            XCTAssertEqual(problem?.rawValue, c["expect"] as? String, message)
            if let problem {
                XCTAssertEqual(problem.label, labels[problem.rawValue], message)
                XCTAssertEqual(problem.actionLabel, actionLabels[problem.rawValue], message)
            }
        }
    }

    /// The typed classes' copy, as the desktop and the engine read it.
    func testRunErrorClassesReadTheSameAsTheDesktop() throws {
        let v = try load("vectors/run-errors.json")
        let classes = try XCTUnwrap(v["classes"] as? [String: [String: String]])
        XCTAssertEqual(Set(classes.keys), Set(RunErrorClass.allCases.map(\.rawValue)))
        for (name, copy) in classes {
            let errorClass = try XCTUnwrap(RunErrorClass(rawValue: name))
            XCTAssertEqual(errorClass.label, copy["label"], name)
            XCTAssertEqual(errorClass.summary, copy["summary"], name)
            XCTAssertEqual(errorClass.actionLabel, copy["actionLabel"], name)
            XCTAssertEqual(errorClass.detailsLabel, copy["detailsLabel"], name)
            XCTAssertEqual(errorClass.retryPrompt, copy["retryPrompt"], name)
        }
        XCTAssertNil(RunErrorClass(rawValue: "somethingNewer"))
    }

    // MARK: Live sync: registry projection and transcript decoding (Android runs these in crates/mobile)

    func testRegistryRowsProjectTheSameWay() throws {
        let vector = try load("vectors/registry-projection.json")
        let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(vector["rows"]))
        let doc = RegistryDoc(deviceId: "parity")
        doc.applyState(seq: 1, full: true, gcFloor: 0, rows: try JSONDecoder().decode([RegistryRow].self, from: data))
        let config = AppConfig(edgeURL: URL(string: "https://edge.invalid")!, mode: .dev, userId: "u", orgId: "o",
                               deviceId: "parity", deviceName: "Parity")
        let store = WorkspaceStore(config: config, doc: doc)
        let expect = try XCTUnwrap(vector["expect"] as? [String: Any])
        XCTAssertEqual(store.devices.map(\.id), strings(expect["devices"]))
        XCTAssertEqual(store.devices.map(\.name), strings(expect["deviceNames"]))
        XCTAssertEqual(store.devices.map(\.capabilities), expect["deviceCapabilities"] as? [[String]])
        XCTAssertEqual(store.spaces.map(\.id), strings(expect["spaces"]))
        let chats = store.chats.sorted { $0.id < $1.id }.map { chat in
            [chat.id, chat.title ?? "-", "\(chat.archived)", chat.config?.harness ?? "-", chat.config?.model ?? "-",
             chat.roomGen.map(String.init) ?? "-", chat.spaceId ?? "-", "\(chat.createdAt)"].joined(separator: "|")
        }
        XCTAssertEqual(chats, strings(expect["chats"]))
        XCTAssertEqual(store.sessions.mapValues(\.status.rawValue), expect["sessions"] as? [String: String])
        XCTAssertEqual(store.pinnedSessionIds, strings(expect["pinned"]))
    }

    private func field(_ value: AnyHashable) -> String {
        switch value.base {
        case let text as String: return "s:\(text)"
        case let flag as Bool: return "b:\(flag)"
        case let number as Int64: return "n:\(number)"
        case let tasks as [TaskItem]: return "tasks:" + tasks.map { $0.text + ($0.done ? "+" : "-") }.joined(separator: ",")
        case let list as [String]: return "list:\(list.count)"
        default: return "?"
        }
    }

    private func part(_ part: MessagePart) -> String {
        switch part {
        case .text(let id, let text): return "text \(id) \(text)"
        case .reasoning(let id, let text): return "reasoning \(id) \(text)"
        case .image(let id, let reference):
            return "image \(id) \(reference.path) \(reference.name) \(reference.mimeType)"
        case .visual(let id, let title, _):
            return "visual \(id) \(title)"
        case .artifact(let id, let artifactId, let title, let format, let visibility, _):
            return "artifact \(id) \(artifactId) \(format) \(visibility) \(title)"
        case .tool(let id, let call, let isError, let resolved):
            let fields = call.fields.keys.sorted().map { "\($0)=\(field(call.fields[$0]!))" }.joined(separator: ",")
            return "tool \(id) \(call.tag) resolved=\(resolved) error=\(isError) fields=\(fields)"
        case .input(let id, let requestId, let questions, let resolved):
            return "input \(id) request=\(requestId) questions=\(questions.count) resolved=\(resolved)"
        case .error(let id, let message, let reauth, let errorClass):
            return "error \(id) \(message) reauth=\(reauth?.rawValue ?? "-")" + (errorClass.map { " class=\($0.rawValue)" } ?? "")
        }
    }

    private func gateSummary(_ gate: QueueDeliveryGate?) -> String {
        switch gate {
        case .editing(let owner, let expires): return "editing \(owner) \(expires)"
        case .reviewRequired(let owner): return "review \(owner)"
        case nil: return "-"
        }
    }

    func testSessionDocsDecodeTheSameWay() throws {
        for c in try rows(try load("vectors/transcript-decode.json"), "cases") {
            let name = c["name"] as? String ?? "?"
            let messages = (c["messages"] as? [Any]) ?? []
            let entries = SessionStore.joinContinuations(messages.compactMap { SessionStore.entryFrom(LoroValue.fromJSON($0)) })
            let expected = try rows(c, "entries")
            XCTAssertEqual(entries.map { e in
                "\(e.id)|\(e.role.rawValue)|\(e.status?.rawValue ?? "-")|\(e.deviceId)|\(e.createdAt)"
            }, expected.map { $0["entry"] as? String ?? "" }, name)
            XCTAssertEqual(entries.map { $0.parts.map(part) }, expected.map { strings($0["parts"]) }, name)
            let queue = ((c["queue"] as? [Any]) ?? []).compactMap { SessionStore.queuedFrom(LoroValue.fromJSON($0)) }
            XCTAssertEqual(queue.map { q in
                [q.id, q.text, "\(q.holdForTurnEnd)", gateSummary(q.deliveryGate), q.issuedBy, "\(q.issuedAt)",
                 "\(q.attachments.count)"].joined(separator: "|")
            }, strings(c["rows"]), name)
        }
    }

    // MARK: Presence (Android runs this rule in crates/mobile)

    func testThePresenceRuleMatches() throws {
        let vector = try load("vectors/presence-rule.json")
        XCTAssertEqual(PresenceRule.liveFreshMs, (vector["liveFreshMs"] as? NSNumber)?.int64Value)
        XCTAssertEqual(PresenceRule.darkMs, (vector["darkMs"] as? NSNumber)?.int64Value)
        XCTAssertEqual(PresenceRule.warmupMs, (vector["warmupMs"] as? NSNumber)?.int64Value)
        for c in try rows(vector, "cases") {
            let name = c["name"] as? String ?? "?"
            let now = try XCTUnwrap((c["now"] as? NSNumber)?.int64Value)
            let received = (c["received"] as? NSNumber)?.int64Value
            let connected = c["connected"] as? Bool ?? false
            let joinedAt = (c["joinedAt"] as? NSNumber)?.int64Value
            let row = (c["rowLastSeen"] as? NSNumber)?.int64Value
            let status = PresenceRule.status(now: now, received: received, connected: connected, joinedAt: joinedAt,
                                             rowLastSeen: row)
            XCTAssertEqual("\(status)", c["status"] as? String, name)
            let liveness = PresenceRule.liveness(now: now, received: received, connected: connected,
                                                 joinedAt: joinedAt, rowLastSeen: row)
            XCTAssertEqual("\(liveness)", c["liveness"] as? String, name)
            XCTAssertEqual(PresenceRule.nextChange(after: now, received: received, connected: connected,
                                                   joinedAt: joinedAt, rowLastSeen: row),
                           (c["nextChange"] as? NSNumber)?.int64Value, name)
        }
    }

    // MARK: Remote-control gate (#379; the host runs `hostReplies` in crates/rpc/src/remote_control.rs)

    private func remoteControlAnswer(_ text: String?) -> RemoteControlAnswer? {
        switch text {
        case "on": return .on
        case "off:false": return .off(deviceAllowed: false)
        case "off:true": return .off(deviceAllowed: true)
        case "off:null": return .off(deviceAllowed: nil)
        case "unreachable": return .unreachable
        case "failed": return .failed
        default: return nil
        }
    }

    private func relayError(_ name: String) -> RelayError? {
        switch name {
        case "hostOffline": return .hostOffline
        case "notConnected": return .notConnected
        case "timeout": return .timeout
        case "rpc": return .rpc("synthetic refusal")
        default: return nil
        }
    }

    /// #418, #421, #422: how the phone names itself on a relayed request,
    /// the same rule the engine runs (`harness_rpc::stamp_relay_caller`).
    /// Fails on the base: the stub stamps nothing.
    func testTheRelayCallerRuleMatches() throws {
        let v = try load("vectors/relay-caller.json")
        XCTAssertEqual(RelayCaller.param, v["param"] as? String)
        XCTAssertEqual(RelayCaller.unknownCaller, v["unknownCaller"] as? String)
        let cases = try rows(v, "cases")
        XCTAssertGreaterThanOrEqual(cases.count, 20)
        func same(_ a: Any?, _ b: Any?) -> Bool {
            let wrap: (Any?) -> Data? = { value in
                try? JSONSerialization.data(withJSONObject: [value ?? NSNull()], options: [.sortedKeys, .fragmentsAllowed])
            }
            return wrap(a) == wrap(b)
        }
        for c in cases {
            let name = c["name"] as? String ?? "?"
            let device = try XCTUnwrap(c["deviceId"] as? String, name)
            let params = c["params"] ?? NSNull()
            let expected = c["stamped"] ?? NSNull()
            let got = RelayCaller.stamp(json: params, deviceId: device)
            XCTAssertTrue(same(got, expected), "\(name): got \(got), want \(expected)")
            // The typed form DeviceRelayClient uses agrees on every object case.
            if let object = params as? [String: Any] {
                XCTAssertTrue(same(RelayCaller.stamp(object, deviceId: device), expected), "\(name) (typed)")
            }
        }
    }

    func testTheRemoteControlGateMatches() throws {
        let v = try load("vectors/remote-control-gate.json")
        XCTAssertEqual(RemoteControlGate.method, v["method"] as? String)
        XCTAssertEqual(RemoteControlGate.callerParam, v["callerParam"] as? String)
        XCTAssertEqual(RemoteControlGate.checkTimeoutSeconds, (v["checkTimeoutSeconds"] as? NSNumber)?.uint64Value)
        XCTAssertEqual(RemoteControlGate.staleAfterMs, (v["staleAfterMs"] as? NSNumber)?.int64Value)
        let params = RemoteControlGate.params(phoneDeviceId: "phone-synthetic")
        XCTAssertEqual(Array(params.keys), [v["callerParam"] as? String].compactMap { $0 })
        XCTAssertEqual(params[RemoteControlGate.callerParam] as? String, "phone-synthetic")

        let copy = try XCTUnwrap(v["copy"] as? [String: Any])
        let host = "Studio Mac"
        func filled(_ key: String) -> String? { (copy[key] as? String)?.replacingOccurrences(of: "{host}", with: host) }
        XCTAssertEqual(RemoteControlGate.title, copy["title"] as? String)
        XCTAssertEqual(RemoteControlGate.body(host: host), filled("body"))
        XCTAssertEqual(RemoteControlGate.accessibilityLabel(host: host), filled("accessibilityLabel"))
        XCTAssertEqual(RemoteControlGate.sendHint(host: host), filled("sendHint"))
        XCTAssertEqual(RemoteControlGate.checkAgain, copy["checkAgain"] as? String)
        XCTAssertEqual(RemoteControlGate.checking, copy["checking"] as? String)
        XCTAssertEqual(RemoteControlGate.placeholder, copy["placeholder"] as? String)
        XCTAssertEqual(RemoteControlGate.hostFallback, copy["hostFallback"] as? String)
        for words in strings(copy["settingsPath"]) {
            XCTAssertTrue(RemoteControlGate.body(host: host).contains(words), "the body names \(words)")
        }

        // The host's replies, as the phone reads them.
        for c in try rows(v, "hostReplies") {
            let reply = try XCTUnwrap(c["reply"] as? [String: Any])
            let enabled = try XCTUnwrap(reply["enabled"] as? Bool)
            let expected: RemoteControlAnswer = enabled ? .on : .off(deviceAllowed: reply["deviceAllowed"] as? Bool)
            XCTAssertEqual(RemoteControlGate.answer(reply: reply), expected, c["name"] as? String ?? "?")
        }
        for c in try rows(v, "answers") {
            let name = c["name"] as? String ?? "?"
            let expected = try XCTUnwrap(remoteControlAnswer(c["answer"] as? String), name)
            if let reply = c["reply"] as? [String: Any] {
                XCTAssertEqual(RemoteControlGate.answer(reply: reply), expected, name)
            } else {
                let error = try XCTUnwrap(relayError(try XCTUnwrap(c["error"] as? String)), name)
                XCTAssertEqual(RemoteControlGate.answer(error: error), expected, name)
            }
        }

        for c in try rows(v, "cases") {
            let name = c["name"] as? String ?? "?"
            let check = remoteControlAnswer(c["answer"] as? String).map {
                RemoteControlCheck(answer: $0, receivedAtMs: (c["receivedAtMs"] as! NSNumber).int64Value)
            }
            let hostStatus: HostStatus = switch c["hostStatus"] as? String {
            case "online": .online
            case "offline": .offline
            default: .unknown
            }
            let activeSince = (c["activeSinceMs"] as! NSNumber).int64Value
            let now = (c["nowMs"] as! NSNumber).int64Value
            let gate = RemoteControlGate.gate(check: check, activeSinceMs: activeSince, nowMs: now,
                                              hostStatus: hostStatus, phoneOnline: c["phoneOnline"] as! Bool,
                                              hostName: c["host"] as! String)
            let expected = c["gate"] as! String
            if expected == "open" {
                XCTAssertEqual(gate, .open, name)
            } else {
                XCTAssertEqual(gate, .remoteControlOff(host: String(expected.dropFirst("off:".count))), name)
            }
            XCTAssertEqual(RemoteControlGate.needsCheck(check: check, activeSinceMs: activeSince, nowMs: now,
                                                        checking: false),
                           c["needsCheck"] as? Bool, name)
        }
    }

    // MARK: Cloud sandboxes (the desktop runs the same cases in harness-ui's codegraff_sandboxes)
    //
    // The phone reaches cloud sandboxes through one of its computers' engines, which does the
    // gateway side of this file itself (sign-in, call plans, state words, error sentences; the
    // engine's codegraff_auth tests). What the phone owns, and is pinned here, is how a list
    // the engine sends reads: row titles and details, buttons, rates, size choices and the
    // running summary.

    private func decode<T: Decodable>(_ type: T.Type, _ object: Any?) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(object), options: [.fragmentsAllowed])
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func cloudNow(_ vector: [String: Any]) throws -> Date {
        Date(timeIntervalSince1970: try XCTUnwrap((vector["now"] as? NSNumber)?.doubleValue))
    }

    func testCloudSandboxRowsReadTheSameAsTheDesktop() throws {
        let vector = try load("vectors/cloud-sandbox.json")
        let now = try cloudNow(vector)
        let cases = try rows(vector, "rows")
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let sandbox = try decode(CodegraffSandbox.self, c["sandbox"])
            XCTAssertEqual(CloudSandboxRules.title(sandbox), c["title"] as? String, "\(c)")
            XCTAssertEqual(CloudSandboxRules.detail(sandbox, now: now), c["detail"] as? String, "\(c)")
            XCTAssertEqual(CloudSandboxRules.canStart(sandbox), c["canStart"] as? Bool, "\(c)")
            XCTAssertEqual(CloudSandboxRules.canStop(sandbox), c["canStop"] as? Bool, "\(c)")
            if CloudSandboxRules.canStart(sandbox) {
                XCTAssertEqual(CloudSandboxRules.startLabels(sandbox).label, c["startLabel"] as? String, "\(c)")
            } else {
                XCTAssertTrue(c["startLabel"] is NSNull, "\(c)")
            }
        }
    }

    func testCloudSandboxRatesAndSizeChoicesReadTheSame() throws {
        let vector = try load("vectors/cloud-sandbox.json")
        for c in try rows(vector, "rates") {
            let micro = try XCTUnwrap((c["microUsd"] as? NSNumber)?.int64Value)
            XCTAssertEqual(CloudSandboxRules.formatRate(micro), c["text"] as? String, "\(c)")
        }
        for c in try rows(vector, "sizeChoices") {
            let size = try decode(PersonalSize.self, c["size"])
            XCTAssertEqual(CloudSandboxRules.sizeTitle(size), c["title"] as? String, "\(c)")
            XCTAssertEqual(CloudSandboxRules.sizeDetail(size), c["detail"] as? String, "\(c)")
        }
    }

    func testCloudSandboxRunningSummariesReadTheSame() throws {
        let vector = try load("vectors/cloud-sandbox.json")
        let now = try cloudNow(vector)
        for c in try rows(vector, "summaries") {
            let list = CodegraffSandboxes(enabled: true, sandboxes: try decode([CodegraffSandbox].self, c["sandboxes"]))
            let summary = try XCTUnwrap(CloudSandboxRules.runningSummary(list, now: now), "\(c)")
            XCTAssertEqual(summary.label, c["label"] as? String, "\(c)")
            XCTAssertEqual(summary.detail, c["detail"] as? String, "\(c)")
            XCTAssertEqual(CloudSandboxRules.compactTooltip(summary), c["tooltip"] as? String, "\(c)")
        }
    }

    /// A create names a size id and the engine sends that size's machine: the id the phone picks
    /// must be the one whose machine the vector's createLarge body carries, and with no pick the
    /// default size is used.
    func testCloudSandboxCreatePicksTheSizeTheVectorSends() throws {
        let vector = try load("vectors/cloud-sandbox.json")
        let personal = try XCTUnwrap(vector["personalSizes"] as? [String: Any])
        let sizes = try decode([PersonalSize].self, personal["sizes"])
        let plans = try XCTUnwrap(vector["plans"] as? [String: Any])
        let createLarge = try XCTUnwrap(plans["createLarge"] as? [[String: Any]])
        let body = try XCTUnwrap(createLarge.first { ($0["method"] as? String) == "POST" }?["body"] as? [String: Any])
        let large = try XCTUnwrap(CloudSandboxRules.selectedSize(sizes, picked: "large"))
        XCTAssertEqual(large.cpu, (body["cpu"] as? NSNumber)?.intValue)
        XCTAssertEqual(large.memoryGiB, (body["memory"] as? NSNumber)?.intValue)
        XCTAssertEqual(large.diskGiB, (body["disk"] as? NSNumber)?.intValue)
        XCTAssertEqual(CloudSandboxRules.selectedSize(sizes, picked: nil)?.id, "standard")
        XCTAssertEqual(CloudSandboxRules.selectedSize(sizes, picked: "gone")?.id, "standard")
        XCTAssertNil(CloudSandboxRules.selectedSize([], picked: nil), "no sizes: today's create")
    }

    // MARK: Privacy killswitch (protocol/privacy-killswitch.json)

    func testPrivacyKillswitchMatchesTheSharedVector() throws {
        let url = Self.root.appendingPathComponent("protocol/privacy-killswitch.json")
        let data = try Data(contentsOf: url)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try rows(json, "cases")
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let name = c["name"] as? String ?? "?"
            var env: [String: String] = [:]
            if let raw = c["env"] as? [String: Any] {
                for (key, value) in raw {
                    env[key] = value as? String ?? "\(value)"
                }
            }
            let expect = try XCTUnwrap(c["expect"] as? [String: Any], name)
            func flag(_ key: String) throws -> Bool {
                if let value = expect[key] as? Bool { return value }
                if let number = expect[key] as? NSNumber { return number.boolValue }
                XCTFail("\(name): missing \(key)")
                return false
            }
            let got = PrivacyKillswitch.decide(
                consent: c["consent"] as! Bool,
                crashConsent: c["crashConsent"] as! Bool,
                env: env
            )
            XCTAssertEqual(got.doNotTrack, try flag("doNotTrack"), name)
            XCTAssertEqual(got.offline, try flag("offline"), name)
            XCTAssertEqual(got.productTelemetry, try flag("productTelemetry"), name)
            XCTAssertEqual(got.crashUpload, try flag("crashUpload"), name)
            XCTAssertEqual(got.backgroundNetwork, try flag("backgroundNetwork"), name)
            XCTAssertEqual(got.createTelemetryId, try flag("createTelemetryId"), name)
        }
    }

    // MARK: Parakeet transcription picker (vectors/transcription.json)

    func testTranscriptionPickerRulesMatch() throws {
        let vector = try load("vectors/transcription.json")

        // Catalog pin
        let catalog = try XCTUnwrap(vector["catalog"] as? [String: Any])
        XCTAssertEqual(VoiceTranscriptionRules.modelId, catalog["modelId"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.modelTitle, catalog["title"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.fileName, catalog["fileName"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.sha256, catalog["sha256"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.modelBytes, (catalog["bytes"] as? NSNumber)?.uint64Value)
        XCTAssertEqual(VoiceTranscriptionRules.convertedBytes, (catalog["convertedBytes"] as? NSNumber)?.uint64Value)
        XCTAssertEqual(VoiceTranscriptionRules.engineTag, catalog["engineTag"] as? String)

        let cohereCat = try XCTUnwrap(vector["cohereCatalog"] as? [String: Any])
        XCTAssertEqual(VoiceTranscriptionRules.cohereModelId, cohereCat["modelId"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.cohereModelTitle, cohereCat["title"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.cohereModelFileName, cohereCat["fileName"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.cohereWeightsSha256, cohereCat["sha256"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.cohereModelBytes, (cohereCat["bytes"] as? NSNumber)?.uint64Value)
        XCTAssertEqual(VoiceTranscriptionRules.cohereConvertedBytes, (cohereCat["convertedBytes"] as? NSNumber)?.uint64Value)
        XCTAssertEqual(VoiceTranscriptionRules.cohereEngineTag, cohereCat["engineTag"] as? String)
        XCTAssertEqual(OnDeviceCohereModelSpec.cohereNano.id, cohereCat["modelId"] as? String)
        XCTAssertEqual(OnDeviceCohereModelSpec.cohereNano.weights.sha256, cohereCat["sha256"] as? String)
        XCTAssertEqual(OnDeviceCohereModelSpec.cohereNano.weights.bytes, (cohereCat["bytes"] as? NSNumber)?.uint64Value)
        XCTAssertEqual(OnDeviceCohereModelSpec.cohereNano.engineTag, cohereCat["engineTag"] as? String)

        let cohere2BCat = try XCTUnwrap(vector["cohere2BCatalog"] as? [String: Any])
        XCTAssertEqual(VoiceTranscriptionRules.cohere2BModelId, cohere2BCat["modelId"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.cohere2BModelTitle, cohere2BCat["title"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.cohere2BModelFileName, cohere2BCat["fileName"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.cohere2BWeightsSha256, cohere2BCat["sha256"] as? String)
        XCTAssertEqual(VoiceTranscriptionRules.cohere2BModelBytes, (cohere2BCat["bytes"] as? NSNumber)?.uint64Value)
        XCTAssertEqual(VoiceTranscriptionRules.cohere2BConvertedBytes, (cohere2BCat["convertedBytes"] as? NSNumber)?.uint64Value)
        XCTAssertEqual(VoiceTranscriptionRules.cohere2BEngineTag, cohere2BCat["engineTag"] as? String)
        XCTAssertEqual(OnDeviceCohereModelSpec.cohere2B.id, cohere2BCat["modelId"] as? String)
        XCTAssertEqual(OnDeviceCohereModelSpec.cohere2B.weights.sha256, cohere2BCat["sha256"] as? String)
        XCTAssertEqual(OnDeviceCohereModelSpec.cohere2B.weights.bytes, (cohere2BCat["bytes"] as? NSNumber)?.uint64Value)
        XCTAssertEqual(OnDeviceCohereModelSpec.cohere2B.engineTag, cohere2BCat["engineTag"] as? String)

        // Audio limits
        let limits = try XCTUnwrap(vector["audioLimits"] as? [String: Any])
        XCTAssertEqual(VoiceCaptureRules.sampleRate, (limits["sampleRate"] as? NSNumber)?.intValue)
        XCTAssertEqual(VoiceCaptureRules.minTakeSamples, (limits["minTakeSamples"] as? NSNumber)?.intValue)
        XCTAssertEqual(VoiceCaptureRules.maxTakeSamples, (limits["maxTakeSamples"] as? NSNumber)?.intValue)
        XCTAssertEqual(VoiceCaptureRules.maxAudioBytes, (limits["maxAudioBytes"] as? NSNumber)?.intValue)
        XCTAssertEqual(VoiceCaptureRules.maxChunkBytes, (limits["maxChunkBytes"] as? NSNumber)?.intValue)
        XCTAssertEqual(VoiceCaptureRules.silenceThresholdMs, (limits["silenceThresholdMs"] as? NSNumber)?.int64Value)

        // iOS provider resolution
        for c in try rows(vector, "iosProviderCases") {
            let stored = c["storedRaw"] as? String
            let got = VoiceTranscriptionRules.resolveProvider(storedRaw: stored)
            XCTAssertEqual(got.rawValue, c["expect"] as? String, "\(c)")
        }

        // iOS host selection priority
        for c in try rows(vector, "iosHostCases") {
            let name = c["name"] as? String ?? "?"
            let chatHostId = c["chatHostId"] as? String
            let rawDevices = try rows(c, "devices")
            var devices: [DeviceRow] = []
            var onlineSet: Set<String> = []
            for d in rawDevices {
                let id = d["id"] as? String ?? ""
                let platform = d["platform"] as? String ?? "macos"
                let online = d["online"] as? Bool ?? false
                let canHost = d["canHostSessions"] as? Bool ?? true
                // Only include rows where DeviceRow.canHostSessions reflects canHost
                if canHost {
                    devices.append(DeviceRow(id: id, name: id, platform: platform))
                } else {
                    devices.append(DeviceRow(id: id, name: id, platform: "ios"))
                }
                if online { onlineSet.insert(id) }
            }
            let got = VoiceTranscriptionRules.selectHost(
                chatHostId: chatHostId,
                devices: devices,
                online: { onlineSet.contains($0) }
            )
            let expect = try XCTUnwrap(c["expect"] as? [String: Any], name)
            XCTAssertEqual(got.status.rawValue, expect["status"] as? String, name)
            XCTAssertEqual(got.deviceId, expect["deviceId"] as? String, name)
        }

        // iOS host action
        for c in try rows(vector, "iosActionCases") {
            let name = c["name"] as? String ?? "?"
            let status = HostDictationStatus(
                platformSupported: c["platformSupported"] as? Bool ?? false,
                workerAvailable: c["workerAvailable"] as? Bool ?? false,
                modelId: VoiceTranscriptionRules.modelId,
                title: VoiceTranscriptionRules.modelTitle,
                installed: c["installed"] as? Bool ?? false,
                phase: c["phase"] as? String ?? "idle",
                partBytes: 0,
                totalBytes: VoiceTranscriptionRules.modelBytes,
                convertedBytes: VoiceTranscriptionRules.convertedBytes,
                failure: nil
            )
            let got = VoiceTranscriptionRules.hostAction(status: status)
            XCTAssertEqual(got.rawValue, c["expect"] as? String, name)
        }
    }

    // MARK: Haptic landings (vectors/haptic-landings.json; nanoui's detents.zig runs the same cases)

    private func floats(_ value: Any?) throws -> [Float] {
        try XCTUnwrap(value as? [NSNumber], "a list of numbers").map(\.floatValue)
    }

    /// A vector index: a number, or null for none.
    private func index(_ value: Any?) throws -> Int? {
        if value is NSNull { return nil }
        return try XCTUnwrap(value as? NSNumber, "an index or null").intValue
    }

    private func landingInput(_ value: Any?) throws -> HapticLanding.Input {
        switch value as? String {
        case "drag": return .drag
        case "other": return .other
        default:
            XCTFail("input is \"drag\" or \"other\", not \(value ?? "nil")")
            throw CocoaError(.coderInvalidValue)
        }
    }

    /// Feeds each case's frames to a fresh rule: `step` applies one frame and answers (fired, at).
    private func runLandings(_ cases: [[String: Any]], kind: String,
                             reset: () -> Void,
                             step: ([String: Any], HapticLanding.Input) throws -> (Int?, Int?)) throws -> Int {
        var checked = 0
        for c in cases {
            let name = "\(kind): \(c["name"] as? String ?? "?")"
            reset()
            let frames = try XCTUnwrap(c["frames"] as? [[String: Any]], name)
            XCTAssertFalse(frames.isEmpty, name)
            for (n, frame) in frames.enumerated() {
                if frame["reset"] as? Bool == true {
                    reset()
                    continue
                }
                let (fired, at) = try step(frame, try landingInput(frame["input"]))
                XCTAssertEqual(fired, try index(frame["fire"]), "\(name), frame \(n): fire")
                if let want = frame["at"] {
                    XCTAssertEqual(at, try index(want), "\(name), frame \(n): at")
                }
                checked += 1
            }
        }
        return checked
    }

    func testHapticLandingsMatchTheSharedVector() throws {
        let vector = try load("vectors/haptic-landings.json")
        XCTAssertEqual(Set(vector.keys), ["about", "detents", "steps", "zones"],
                       "a new kind of landing needs a runner here")
        var checked = 0

        var detents = HapticLanding.Detents()
        for c in try rows(vector, "detents") {
            let targets = try floats(c["targets"])
            let options = HapticLanding.Detents.Options(
                radius: try XCTUnwrap(c["radius"] as? NSNumber).floatValue,
                hysteresis: try XCTUnwrap(c["hysteresis"] as? NSNumber).floatValue)
            checked += try runLandings([c], kind: "detents", reset: { detents.reset() }) { frame, input in
                let value = try XCTUnwrap(frame["value"] as? NSNumber).floatValue
                let fired = detents.update(value, targets: targets, options: options, input: input)
                return (fired, detents.at)
            }
        }

        var steps = HapticLanding.Steps()
        for c in try rows(vector, "steps") {
            let edges = try floats(c["edges"])
            let hysteresis = try XCTUnwrap(c["hysteresis"] as? NSNumber).floatValue
            checked += try runLandings([c], kind: "steps", reset: { steps.reset() }) { frame, input in
                let value = try XCTUnwrap(frame["value"] as? NSNumber).floatValue
                return (steps.update(value, edges: edges, hysteresis: hysteresis, input: input), steps.at)
            }
        }

        var zones = HapticLanding.Zones()
        for c in try rows(vector, "zones") {
            let rects = try XCTUnwrap(c["rects"] as? [[NSNumber]]).map { r in
                HapticLanding.Rect(x: r[0].floatValue, y: r[1].floatValue, w: r[2].floatValue, h: r[3].floatValue)
            }
            let hysteresis = try XCTUnwrap(c["hysteresis"] as? NSNumber).floatValue
            checked += try runLandings([c], kind: "zones", reset: { zones.reset() }) { frame, input in
                let point = HapticLanding.Point(x: try XCTUnwrap(frame["x"] as? NSNumber).floatValue,
                                                y: try XCTUnwrap(frame["y"] as? NSNumber).floatValue)
                return (zones.update(point, rects: rects, hysteresis: hysteresis, input: input), zones.at)
            }
        }

        let frames = ["detents", "steps", "zones"].flatMap { (vector[$0] as? [[String: Any]]) ?? [] }
            .flatMap { ($0["frames"] as? [[String: Any]]) ?? [] }
            .filter { $0["reset"] as? Bool != true }
        XCTAssertGreaterThan(frames.count, 0)
        XCTAssertEqual(checked, frames.count, "every frame of the vector ran")
    }
    // MARK: Attachment refs (vectors/attachment-refs.json, #436; the desktop runs the same cases in parity_attachment_refs.zig)

    func testAttachmentRefsHeadersAndPictureExtensions() throws {
        let vector = try load("vectors/attachment-refs.json")
        XCTAssertEqual(AttachmentRefs.imageHeader, vector["imageHeader"] as? String)
        XCTAssertEqual(AttachmentRefs.fileHeader, vector["fileHeader"] as? String)
        XCTAssertEqual(attachedFilesHeader, vector["fileHeader"] as? String)
        XCTAssertEqual(AttachmentRefs.legacyImageHeaders, strings(vector["legacyImageHeaders"]))
        XCTAssertEqual(AttachmentRefs.imageExtensions, strings(vector["imageExtensions"]))
    }

    func testAttachmentRefsWrite() throws {
        let vector = try load("vectors/attachment-refs.json")
        for c in try rows(vector, "write") {
            let name = c["name"] as? String ?? ""
            let body = try XCTUnwrap(c["body"] as? String, name)
            let images = strings(c["images"]), files = strings(c["files"])
            let expect = try XCTUnwrap(c["expect"] as? String, name)
            XCTAssertEqual(AttachmentRefs.write(body: body, images: images, files: files), expect, name)
            // What the composer sends (ComposerView): files, then images.
            XCTAssertEqual(withAttachments(text: withFileAttachments(text: body, paths: files), paths: images), expect, name)
            let back = AttachmentRefs.parse(expect)
            XCTAssertEqual(back.text, body, name)
            XCTAssertEqual(back.refs, files.map { AttachmentRef(path: $0, kind: .file) } + images.map { AttachmentRef(path: $0, kind: .image) }, name)
        }
    }

    func testAttachmentRefsParse() throws {
        let vector = try load("vectors/attachment-refs.json")
        for c in try rows(vector, "parse") {
            let name = c["name"] as? String ?? ""
            let expect = try XCTUnwrap(c["expect"] as? [String: Any], name)
            let refs = try XCTUnwrap(expect["refs"] as? [[String: String]], name)
            let got = AttachmentRefs.parse(try XCTUnwrap(c["text"] as? String, name))
            XCTAssertEqual(got.text, expect["text"] as? String, name)
            XCTAssertEqual(got.refs.map { [$0.path, $0.kind.rawValue] }, refs.map { [$0["path"] ?? "", $0["kind"] ?? ""] }, name)
        }
    }

    /// What a user bubble shows for each case: images as pictures, every other
    /// ref as a file row, and the text left over.
    func testTranscriptShowsAttachmentRefsByKind() throws {
        let vector = try load("vectors/attachment-refs.json")
        for c in try rows(vector, "parse") {
            let name = c["name"] as? String ?? ""
            let text = try XCTUnwrap(c["text"] as? String, name)
            let expect = try XCTUnwrap(c["expect"] as? [String: Any], name)
            let refs = try XCTUnwrap(expect["refs"] as? [[String: String]], name)
            let shown = parseUserMessage(text)
            XCTAssertEqual(shown.images.map(\.path), refs.filter { $0["kind"] == "image" }.compactMap { $0["path"] }, name)
            XCTAssertEqual(shown.files.map(\.path), refs.filter { $0["kind"] == "file" }.compactMap { $0["path"] }, name)
            let body = try XCTUnwrap(expect["text"] as? String, name)
            let placeholder = !refs.isEmpty && (body == attachmentOnlyText || body == fileAttachmentOnlyText)
            XCTAssertEqual(shown.text, placeholder ? "" : body, name)
        }
    }
}
