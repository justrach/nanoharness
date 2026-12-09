// #379: the composer's remote-control gate. A chat hosted on a computer with
// Settings → Devices → Allow remote control off explains itself and refuses to
// submit, instead of letting a prompt go and showing a bare "Waiting for…".
// Rows RC-* in docs/test-plans/ios-remote-control-off.md. Synthetic hosts only
// ("Studio Mac", "Build PC"); injected clocks; no network.

import XCTest
@testable import Harness

@MainActor
final class RemoteControlGateTests: XCTestCase {
    private let studio = "Studio Mac"
    private let t0: Int64 = 1_000_000

    private func check(_ answer: RemoteControlAnswer, at ms: Int64) -> RemoteControlCheck {
        RemoteControlCheck(answer: answer, receivedAtMs: ms)
    }

    private func gate(_ check: RemoteControlCheck?, now: Int64? = nil, activeSince: Int64? = nil,
                      host: HostStatus = .online, phoneOnline: Bool = true,
                      name: String = "Studio Mac") -> ComposerGate {
        RemoteControlGate.gate(check: check, activeSinceMs: activeSince ?? t0, nowMs: now ?? t0 + 2_000,
                               hostStatus: host, phoneOnline: phoneOnline, hostName: name)
    }

    // MARK: RC-1, RC-2: a confirmed off closes the composer and says why

    func testAConfirmedOffHostClosesTheComposerAndNamesIt() {
        let closed = gate(check(.off(deviceAllowed: false), at: t0 + 1_000))
        XCTAssertEqual(closed, .remoteControlOff(host: studio))
        XCTAssertFalse(closed.maySubmit, "a closed gate must refuse new prompts and follow-ups")
        XCTAssertTrue(ComposerGate.open.maySubmit)
        // Presence not yet in: the answer itself is the evidence the host is there.
        XCTAssertEqual(gate(check(.off(deviceAllowed: false), at: t0 + 1_000), host: .unknown),
                       .remoteControlOff(host: studio))
    }

    func testTheGateReadsAsTheIssueAsks() {
        XCTAssertEqual(RemoteControlGate.title, "Remote control is off")
        XCTAssertEqual(RemoteControlGate.body(host: studio),
                       "To send a prompt, open Settings → Devices on Studio Mac and turn on Allow remote control.")
        XCTAssertEqual(RemoteControlGate.checkAgain, "Check again")
        XCTAssertEqual(RemoteControlGate.placeholder, "Sending unavailable")
        XCTAssertEqual(RemoteControlGate.checkAgainLabel(checking: false), "Check again")
        XCTAssertEqual(RemoteControlGate.checkAgainLabel(checking: true), "Checking…")
    }

    // MARK: RC-E6, RC-E13: the host's own name, never "Mac"

    func testTheGateNamesTheHostNotAMac() {
        let pc = gate(check(.off(deviceAllowed: false), at: t0 + 1_000), name: "Build PC")
        XCTAssertEqual(pc, .remoteControlOff(host: "Build PC"))
        XCTAssertEqual(RemoteControlGate.body(host: "Build PC"),
                       "To send a prompt, open Settings → Devices on Build PC and turn on Allow remote control.")
        // A blank device name reads as words the person can place.
        XCTAssertEqual(gate(check(.off(deviceAllowed: false), at: t0 + 1_000), name: "  "),
                       .remoteControlOff(host: "the computer this chat runs on"))
        XCTAssertEqual(RemoteControlGate.hostFallback, "the computer this chat runs on")
    }

    // MARK: RC-E9: VoiceOver

    func testVoiceOverReadsTheNoticeAsOneSentenceAndTheSendHintNamesTheHost() {
        XCTAssertEqual(RemoteControlGate.accessibilityLabel(host: studio),
                       "Remote control is off. To send a prompt, open Settings → Devices on Studio Mac and turn on Allow remote control.")
        XCTAssertEqual(RemoteControlGate.sendHint(host: studio),
                       "Unavailable: remote control is off on Studio Mac.")
    }

    // MARK: RC-5, RC-10: never checked is unknown, and unknown never blocks

    func testNoAnswerYetNeedsACheckAndDoesNotBlock() {
        XCTAssertEqual(gate(nil), .open)
        XCTAssertTrue(RemoteControlGate.needsCheck(check: nil, activeSinceMs: t0, nowMs: t0 + 2_000, checking: false))
        // One check at a time: a check in flight is not asked again.
        XCTAssertFalse(RemoteControlGate.needsCheck(check: nil, activeSinceMs: t0, nowMs: t0 + 2_000, checking: true))
        // A fresh answer needs no check.
        XCTAssertFalse(RemoteControlGate.needsCheck(check: check(.on, at: t0 + 1_000), activeSinceMs: t0,
                                                    nowMs: t0 + 2_000, checking: false))
    }

    // MARK: RC-12, RC-13: the host runs it anyway, or did not say

    func testADeviceTheHostAlwaysAllowsIsNotBlocked() {
        XCTAssertEqual(gate(check(.off(deviceAllowed: true), at: t0 + 1_000)), .open)
        XCTAssertEqual(gate(check(.off(deviceAllowed: false), at: t0 + 1_000)), .remoteControlOff(host: studio),
                       "the same answer for a device the host does not allow closes the gate")
    }

    func testAnOlderHostThatDoesNotSayIsNotBlocked() {
        XCTAssertEqual(gate(check(.off(deviceAllowed: nil), at: t0 + 1_000)), .open)
        XCTAssertEqual(RemoteControlGate.answer(reply: ["enabled": false]), .off(deviceAllowed: nil))
        XCTAssertEqual(RemoteControlGate.answer(reply: ["enabled": false, "deviceAllowed": false]),
                       .off(deviceAllowed: false))
    }

    // MARK: RC-8, RC-9, RC-E3, RC-E12: offline and unreachable keep today's composer

    func testAnOfflineHostKeepsTodaysWaitingBehaviour() {
        let fresh = check(.off(deviceAllowed: false), at: t0 + 1_000)
        XCTAssertEqual(gate(fresh), .remoteControlOff(host: studio), "precondition: the same answer closes it online")
        XCTAssertEqual(gate(fresh, host: .offline), .open, "a host gone offline keeps today's behaviour")
        XCTAssertEqual(gate(fresh, phoneOnline: false), .open, "an offline phone keeps today's behaviour")
        // Today's wording for both is unchanged.
        XCTAssertEqual(SendState.waitingStatusCopy(hostName: studio, phoneOnline: true, hostOffline: true),
                       "Studio Mac is offline — will send when it reconnects")
        XCTAssertEqual(SendState.waitingStatusCopy(hostName: studio, phoneOnline: false),
                       "Phone is offline — waiting for connection")
    }

    func testAFailedOrUnreachableCheckNeverBlocks() {
        XCTAssertEqual(gate(check(.off(deviceAllowed: false), at: t0 + 1_000)), .remoteControlOff(host: studio))
        XCTAssertEqual(gate(check(.unreachable, at: t0 + 1_000)), .open)
        XCTAssertEqual(gate(check(.failed, at: t0 + 1_000)), .open)
        XCTAssertEqual(RemoteControlGate.answer(error: RelayError.hostOffline), .unreachable)
        XCTAssertEqual(RemoteControlGate.answer(error: RelayError.notConnected), .unreachable)
        XCTAssertEqual(RemoteControlGate.answer(error: RelayError.timeout), .unreachable)
        XCTAssertEqual(RemoteControlGate.answer(error: RelayError.rpc("bad params")), .failed)
        XCTAssertEqual(RemoteControlGate.answer(error: CancellationError()), .failed)
        XCTAssertEqual(RemoteControlGate.answer(reply: ["method": "GetRemoteControl"]), .failed)
        XCTAssertEqual(RemoteControlGate.answer(reply: ["enabled": "false"]), .failed)
    }

    // MARK: RC-E7: an old answer is never trusted

    func testAnOldAnswerIsNeverTrusted() {
        let off = check(.off(deviceAllowed: false), at: t0 + 1_000)
        let stale = RemoteControlGate.staleAfterMs
        XCTAssertEqual(stale, 300_000)
        XCTAssertEqual(gate(off, now: t0 + 1_000 + stale - 1), .remoteControlOff(host: studio))
        XCTAssertEqual(gate(off, now: t0 + 1_000 + stale), .open)
        XCTAssertTrue(RemoteControlGate.needsCheck(check: off, activeSinceMs: t0, nowMs: t0 + 1_000 + stale,
                                                   checking: false))
        // From before the app last came back to the foreground.
        XCTAssertEqual(gate(off, activeSince: t0 + 1_001), .open)
        XCTAssertTrue(RemoteControlGate.needsCheck(check: off, activeSinceMs: t0 + 1_001, nowMs: t0 + 2_000,
                                                   checking: false))
        // From the future (the clock went back): not trusted either.
        XCTAssertEqual(gate(check(.off(deviceAllowed: false), at: t0 + 9_000), now: t0 + 2_000), .open)
    }

    // MARK: RC-14, RC-E8: the check names this phone and gives up quickly

    func testTheCheckNamesThisPhoneAndNothingElse() {
        XCTAssertEqual(RemoteControlGate.method, "GetRemoteControl")
        XCTAssertEqual(RemoteControlGate.callerParam, "relayDeviceId")
        let params = RemoteControlGate.params(phoneDeviceId: "phone-synthetic")
        XCTAssertEqual(params.count, 1, "\(params)")
        XCTAssertEqual(params["relayDeviceId"] as? String, "phone-synthetic")
        XCTAssertGreaterThan(RemoteControlGate.checkTimeoutSeconds, 0)
        XCTAssertLessThanOrEqual(RemoteControlGate.checkTimeoutSeconds, 5,
                                 "a slow host must not hold the gate's answer long")
    }

    // MARK: The monitor: per host, in memory, one check at a time

    /// A fetch whose answers the test scripts, counting calls per host.
    @MainActor
    private final class ScriptedHost {
        var answers: [String: [RemoteControlAnswer]] = [:]
        var calls: [String: Int] = [:]
        var clock: Int64

        init(clock: Int64) { self.clock = clock }

        func fetch(_ host: String) async -> RemoteControlAnswer {
            calls[host, default: 0] += 1
            await Task.yield()
            var queue = answers[host] ?? []
            let next = queue.isEmpty ? .unreachable : queue.removeFirst()
            answers[host] = queue
            return next
        }
    }

    private func monitor(_ host: ScriptedHost) -> RemoteControlMonitor {
        RemoteControlMonitor(fetch: { await host.fetch($0) }, now: { host.clock })
    }

    /// RC-E5
    func testTwoHostsAreCheckedSeparately() async {
        let script = ScriptedHost(clock: t0)
        script.answers = ["dev-studio": [.off(deviceAllowed: false)], "dev-build": [.on]]
        let m = monitor(script)
        await m.appBecameActive(visibleHosts: [])
        await m.refresh("dev-studio")
        await m.refresh("dev-build")
        XCTAssertEqual(m.check(for: "dev-studio"), RemoteControlCheck(answer: .off(deviceAllowed: false),
                                                                      receivedAtMs: t0))
        XCTAssertEqual(m.check(for: "dev-build")?.answer, .on)
        XCTAssertEqual(m.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true),
                       .remoteControlOff(host: studio))
        XCTAssertEqual(m.gate(for: "dev-build", hostName: "Build PC", hostStatus: .online, phoneOnline: true),
                       .open)
    }

    /// RC-7, RC-E2: Check again reopens the composer once the host says on.
    func testCheckAgainReopensTheComposerWhenTheHostTurnsItOn() async {
        let script = ScriptedHost(clock: t0)
        script.answers = ["dev-studio": [.off(deviceAllowed: false), .on]]
        let m = monitor(script)
        await m.appBecameActive(visibleHosts: [])
        await m.refresh("dev-studio")
        XCTAssertEqual(m.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true),
                       .remoteControlOff(host: studio))
        script.clock = t0 + 5_000
        await m.refresh("dev-studio")  // Check again
        XCTAssertEqual(script.calls["dev-studio"], 2)
        XCTAssertEqual(m.check(for: "dev-studio"), RemoteControlCheck(answer: .on, receivedAtMs: t0 + 5_000))
        XCTAssertEqual(m.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true), .open)
    }

    /// RC-E1: the setting went off after the composer opened; the next check
    /// (Check again, after a send, or the foreground) closes the gate.
    func testARefreshThatFindsItTurnedOffClosesTheGate() async {
        let script = ScriptedHost(clock: t0)
        script.answers = ["dev-studio": [.on, .off(deviceAllowed: false)]]
        let m = monitor(script)
        await m.appBecameActive(visibleHosts: [])
        await m.refresh("dev-studio")
        XCTAssertEqual(m.check(for: "dev-studio")?.answer, .on)
        XCTAssertEqual(m.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true), .open)
        script.clock = t0 + 30_000
        await m.refresh("dev-studio")
        XCTAssertEqual(m.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true),
                       .remoteControlOff(host: studio))
    }

    /// RC-6, RC-E2, RC-E7: returning to the app marks old answers stale and asks
    /// the visible hosts again; a host not on screen is not asked.
    func testReturningToTheAppRechecksAndDropsTheOldAnswer() async {
        let script = ScriptedHost(clock: t0)
        script.answers = ["dev-studio": [.off(deviceAllowed: false), .on], "dev-build": [.off(deviceAllowed: false)]]
        let m = monitor(script)
        await m.appBecameActive(visibleHosts: [])
        await m.refresh("dev-studio")
        await m.refresh("dev-build")
        XCTAssertEqual(m.gate(for: "dev-build", hostName: "Build PC", hostStatus: .online, phoneOnline: true),
                       .remoteControlOff(host: "Build PC"))

        script.clock = t0 + 60_000
        await m.appBecameActive(visibleHosts: ["dev-studio"])
        XCTAssertEqual(m.activeSinceMs, t0 + 60_000)
        XCTAssertEqual(script.calls["dev-studio"], 2, "the visible host is asked again")
        XCTAssertEqual(script.calls["dev-build"], 1, "a host not on screen is not asked")
        XCTAssertEqual(m.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true), .open)
        // The off from before the app went away is no longer trusted.
        XCTAssertEqual(m.gate(for: "dev-build", hostName: "Build PC", hostStatus: .online, phoneOnline: true),
                       .open)
    }

    /// RC-9: a check that fails replaces an earlier off instead of keeping it.
    func testAFailedRecheckLiftsTheGate() async {
        let script = ScriptedHost(clock: t0)
        script.answers = ["dev-studio": [.off(deviceAllowed: false), .unreachable]]
        let m = monitor(script)
        await m.appBecameActive(visibleHosts: [])
        await m.refresh("dev-studio")
        XCTAssertEqual(m.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true),
                       .remoteControlOff(host: studio))
        script.clock = t0 + 1_000
        await m.refresh("dev-studio")
        XCTAssertEqual(m.check(for: "dev-studio")?.answer, .unreachable)
        XCTAssertEqual(m.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true), .open)
    }

    /// RC-E7: answers live in memory only; a new launch starts unknown.
    func testANewLaunchStartsUnknown() async {
        let script = ScriptedHost(clock: t0)
        script.answers = ["dev-studio": [.off(deviceAllowed: false)]]
        let first = monitor(script)
        await first.appBecameActive(visibleHosts: ["dev-studio"])
        XCTAssertEqual(first.check(for: "dev-studio")?.answer, .off(deviceAllowed: false))

        let relaunched = monitor(script)
        XCTAssertNil(relaunched.check(for: "dev-studio"))
        XCTAssertEqual(relaunched.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true),
                       .open)
    }

    /// RC-E11: two Check again taps ask once.
    func testTwoChecksAtOnceAskTheHostOnce() async {
        let script = ScriptedHost(clock: t0)
        script.answers = ["dev-studio": [.off(deviceAllowed: false), .on]]
        let m = monitor(script)
        await m.appBecameActive(visibleHosts: [])
        async let first: Void = m.refresh("dev-studio")
        async let second: Void = m.refresh("dev-studio")
        _ = await (first, second)
        XCTAssertEqual(script.calls["dev-studio"], 1)
        XCTAssertEqual(m.check(for: "dev-studio")?.answer, .off(deviceAllowed: false))
    }

    /// RC-E8: a check that hasn't answered leaves the composer open and says so.
    func testASlowCheckDoesNotBlock() async {
        var release: CheckedContinuation<RemoteControlAnswer, Never>?
        let m = RemoteControlMonitor(fetch: { _ in
            await withCheckedContinuation { release = $0 }
        }, now: { [t0] in t0 })
        let pending = Task { await m.refresh("dev-studio") }
        for _ in 0..<50 where release == nil { await Task.yield() }
        XCTAssertTrue(m.isChecking("dev-studio"))
        XCTAssertEqual(m.gate(for: "dev-studio", hostName: studio, hostStatus: .online, phoneOnline: true), .open)
        release?.resume(returning: .off(deviceAllowed: false))
        await pending.value
        XCTAssertFalse(m.isChecking("dev-studio"))
        XCTAssertEqual(m.check(for: "dev-studio")?.answer, .off(deviceAllowed: false))
    }

    // MARK: The store: a closed gate sends nothing, queues nothing, adds no bubble

    private func config() -> AppConfig {
        AppConfig(edgeURL: URL(string: "http://localhost:1")!, mode: .dev,
                  userId: "u", orgId: "o", deviceId: "phone-synthetic",
                  deviceName: "Pocket", tokens: nil, devBearer: "u@o")
    }

    private func chat(_ id: String) -> Chat {
        Chat(id: id, deviceId: "dev-studio", title: "Synthetic chat", archived: false, cwd: "/synthetic/project",
             branch: nil, checkoutId: nil, config: nil, lastMessagePreview: nil, lastMessageAt: nil,
             createdAt: 1, spaceId: "space-synthetic", lastSeenAt: nil)
    }

    private func commandKinds(_ store: SessionStore) -> [String] {
        (store.doc.getList(id: "commands").getDeepValue().listValue ?? []).compactMap {
            $0.mapValue?["kind"]?.stringValue
        }
    }

    /// RC-3
    func testAClosedGateSendsNothingAndQueuesNothing() {
        let id = "rc-gate-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: DocDisk.chat2URL(for: id)) }
        let store = SessionStore(chatId: id, config: config())
        store.remoteControlGate = .remoteControlOff(host: studio)

        store.sendRun(prompt: "synthetic prompt", chat: chat(id))
        store.sendSteer(prompt: "synthetic follow-up")
        store.sendWithTransfers(prompt: "synthetic image prompt", chat: chat(id), live: false, transfers: [])
        let queued = store.enqueueMessage(text: "synthetic queued")

        XCTAssertTrue(store.pendingSends.isEmpty, "no sent bubble")
        XCTAssertNil(store.lastSubmittedMessageId)
        XCTAssertEqual(commandKinds(store), [], "no run or steer reaches the doc")
        XCTAssertNil(queued)
        XCTAssertTrue(store.queue.isEmpty, "the blocked prompt is not queued")
        XCTAssertEqual(store.doc.getMovableList(id: "queue").len(), 0)
    }

    /// RC-3: the demo store (UI tests) obeys the same gate.
    func testAClosedGateKeepsTheDemoResponderQuiet() {
        let store = SessionStore(chatId: "rc-gate-demo", config: config(), offline: true)
        var answered: [String] = []
        store.demoResponder = { answered.append($0) }
        store.remoteControlGate = .remoteControlOff(host: studio)
        store.sendRun(prompt: "synthetic prompt", chat: chat("rc-gate-demo"))
        store.sendSteer(prompt: "synthetic follow-up")
        XCTAssertEqual(answered, [])
        store.remoteControlGate = .open
        store.sendRun(prompt: "synthetic prompt", chat: chat("rc-gate-demo"))
        XCTAssertEqual(answered, ["synthetic prompt"])
    }

    /// RC-3 (implementer): an image send under a closed gate stashes no bytes
    /// and starts no escort, so nothing is left behind retrying forever.
    func testAClosedGateStashesNoImageBytes() {
        let id = "rc-gate-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: DocDisk.chat2URL(for: id)) }
        let store = SessionStore(chatId: id, config: config())
        store.remoteControlGate = .remoteControlOff(host: studio)
        let uploadId = UUID().uuidString.lowercased()
        defer { UploadStash.delete(uploadId: uploadId) }
        store.sendWithTransfers(prompt: "synthetic image prompt", chat: chat(id), live: false,
                                transfers: [AttachmentTransfer(uploadId: uploadId, name: "synthetic.png",
                                                               data: Data([0x89, 0x50, 0x4E, 0x47]))])
        // The bytes are stashed before `sendRun` is reached, so only a check
        // at the top of `sendWithTransfers` keeps this empty.
        XCTAssertNil(UploadStash.load(uploadId: uploadId), "no bytes stashed for a prompt that never goes")
        XCTAssertEqual(commandKinds(store), [])
        XCTAssertTrue(store.pendingSends.isEmpty)
    }

    /// RC-3 (implementer): a review sent from the diff sheet while the chat's
    /// composer shows the gate closed is refused and reported, so the sheet
    /// keeps the comments instead of clearing them for a prompt that never left.
    func testAReviewPromptIsRefusedWhileTheGateIsClosed() throws {
        let model = AppModel()
        model.demo = DemoDataset(devices: [], spaces: [], chats: [chat("rc-gate-review")], sessions: [:])
        let target = chat("rc-gate-review")
        let store = try XCTUnwrap(model.sessionStore(for: target))
        var answered: [String] = []
        store.demoResponder = { answered.append($0) }
        store.remoteControlGate = .remoteControlOff(host: studio)
        XCTAssertEqual(model.openStoreRemoteControlGate(target.id), .remoteControlOff(host: studio))
        XCTAssertFalse(model.sendReviewPrompt("synthetic review", for: target))
        XCTAssertEqual(answered, [])
        store.remoteControlGate = .open
        XCTAssertTrue(model.sendReviewPrompt("synthetic review", for: target))
        XCTAssertEqual(answered, ["synthetic review"])
    }

    /// RC-14 (implementer): the live check gives up at the deadline even when
    /// the relay call itself never returns (a dial that hangs).
    func testTheCheckDeadlineDoesNotWaitForAHungCall() async {
        let started = Date()
        do {
            _ = try await RemoteControlDeadline.run(seconds: 0) { () async throws -> Int in
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return 1
            }
            XCTFail("a hung call must not answer")
        } catch {
            XCTAssertEqual(RemoteControlGate.answer(error: error), .unreachable)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        let fast = try? await RemoteControlDeadline.run(seconds: 5) { 7 }
        XCTAssertEqual(fast, 7)
    }

    /// RC-4, RC-E4: what was already sent stays as it was, Stop and question
    /// answers still go, and reopening the gate sends again.
    func testAPromptAlreadyWaitingStaysWaitingWhenTheGateCloses() {
        let id = "rc-gate-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: DocDisk.chat2URL(for: id)) }
        let store = SessionStore(chatId: id, config: config())
        store.sendRun(prompt: "sent before the setting went off", chat: chat(id))
        let waiting = store.pendingSends.map(\.messageId)
        XCTAssertEqual(waiting.count, 1)

        store.remoteControlGate = .remoteControlOff(host: studio)
        XCTAssertEqual(store.pendingSends.map(\.messageId), waiting, "the waiting prompt is neither dropped nor re-sent")
        store.sendInterrupt()
        store.respondInput(requestId: "question-synthetic", answers: [])
        store.sendRun(prompt: "blocked", chat: chat(id))
        XCTAssertEqual(store.pendingSends.map(\.messageId), waiting)
        XCTAssertEqual(commandKinds(store), ["run", "interrupt", "respondInput"])

        store.remoteControlGate = .open
        store.sendRun(prompt: "after it came back on", chat: chat(id))
        XCTAssertEqual(store.pendingSends.count, 2)
        XCTAssertEqual(commandKinds(store), ["run", "interrupt", "respondInput", "run"])
    }
}
