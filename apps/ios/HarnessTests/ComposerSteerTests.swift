// The composer's Steer delivers into the running turn (#432).
// Plan: docs/test-plans/ios-composer-steer.md (CS rows). The table cases live in
// apps/parity/vectors/message-queue.json (`composerDelivery`, `composerSteerOutcome`)
// and run in ParityTests+ComposerSteer.swift; these tests sweep every input and
// drive the store with a stand-in relay.

import Loro
import XCTest
@testable import Harness

@MainActor
final class ComposerSteerTests: XCTestCase {
    private let refusedNotice = "The host didn’t take the steer. Your message is queued for when the turn ends."

    private func store() -> SessionStore {
        SessionStore(chatId: "chat-1", config: AppConfig(
            edgeURL: URL(string: "https://example.test")!,
            mode: .dev, userId: "u1", orgId: "o1",
            deviceId: "ios-test", deviceName: "Test iPhone",
            devBearer: "cmt_dev_test"))
    }

    // MARK: The decision (rule)

    private struct Inputs: CustomStringConvertible {
        var turnRunning, hasAttachments, hostSupportsActions, hostOnline, agentSteers, holdForTurnEnd: Bool
        var description: String {
            "turn=\(turnRunning) attachments=\(hasAttachments) actions=\(hostSupportsActions) "
                + "online=\(hostOnline) agent=\(agentSteers) hold=\(holdForTurnEnd)"
        }
        func decide() -> ComposerDelivery {
            MessageQueue.composerDelivery(turnRunning: turnRunning, hasAttachments: hasAttachments,
                                          hostSupportsActions: hostSupportsActions, hostOnline: hostOnline,
                                          agentSteers: agentSteers, holdForTurnEnd: holdForTurnEnd)
        }
        /// #449's row rule, on the draft as if it were a queued row.
        var rowRuleSteers: Bool {
            let draft = QueuedMessage(id: "draft", text: "Use the shorter example",
                                      attachments: hasAttachments ? ["uploads/synthetic.png"] : [])
            return !holdForTurnEnd && MessageQueue.canSteer(draft, supportsActions: hostSupportsActions,
                                                            supportsSteering: hostOnline && agentSteers,
                                                            pending: false)
        }
    }

    private var everyInput: [Inputs] {
        (0..<64).map { bits in
            Inputs(turnRunning: bits & 1 != 0, hasAttachments: bits & 2 != 0,
                   hostSupportsActions: bits & 4 != 0, hostOnline: bits & 8 != 0,
                   agentSteers: bits & 16 != 0, holdForTurnEnd: bits & 32 != 0)
        }
    }

    /// CS-1
    func testTextOnACapableHostAndAgentSteersIntoTheRunningTurn() {
        let got = Inputs(turnRunning: true, hasAttachments: false, hostSupportsActions: true,
                         hostOnline: true, agentSteers: true, holdForTurnEnd: false).decide()
        XCTAssertEqual(got.action, .steer)
        XCTAssertNil(got.steerBlock)
        XCTAssertEqual(got.chipLabel, "Steer")
        XCTAssertEqual(got.accessibilityLabel, "Steer message")
        XCTAssertNil(got.notice)
    }

    /// CS-2 … CS-5: each reason a chosen Steer waits, named and explained.
    func testEachBlockedSteerWaitsAndSaysWhy() {
        let base = Inputs(turnRunning: true, hasAttachments: false, hostSupportsActions: true,
                          hostOnline: true, agentSteers: true, holdForTurnEnd: false)
        let cases: [(String, (inout Inputs) -> Void, ComposerSteerBlock, String)] = [
            ("attachments", { $0.hasAttachments = true }, .attachments,
             "Steer takes text only, so this message will wait for the turn to end."),
            ("incapable host", { $0.hostSupportsActions = false }, .hostOutdated,
             "Update the chat host to steer. This message will wait for the turn to end."),
            ("offline", { $0.hostOnline = false }, .hostOffline,
             "The chat host is offline, so this message will wait for the turn to end."),
            ("incapable agent", { $0.agentSteers = false }, .agent,
             "This agent can’t take a message mid-turn, so this one will wait for the turn to end."),
        ]
        for (name, change, block, notice) in cases {
            var inputs = base
            change(&inputs)
            let got = inputs.decide()
            XCTAssertEqual(got.action, .queue, name)
            XCTAssertEqual(got.steerBlock, block, name)
            XCTAssertEqual(got.chipLabel, "Queue", "\(name): the chip never says Steer when it can't")
            XCTAssertEqual(got.accessibilityLabel, "Queue message", name)
            XCTAssertEqual(got.notice, notice, name)
        }
    }

    /// CS-6
    func testNoTurnRunningSendsNormallyWhateverTheChoice() {
        for inputs in everyInput where !inputs.turnRunning {
            let got = inputs.decide()
            XCTAssertEqual(got.action, .send, "\(inputs)")
            XCTAssertEqual(got.accessibilityLabel, "Send message", "\(inputs)")
            XCTAssertNil(got.notice, "\(inputs): nothing waits, so nothing to explain")
            XCTAssertNil(got.steerBlock, "\(inputs)")
        }
    }

    /// CS-7
    func testQueueChosenWaitsWithoutANotice() {
        for inputs in everyInput where inputs.turnRunning && inputs.holdForTurnEnd {
            let got = inputs.decide()
            XCTAssertEqual(got.action, .queue, "\(inputs)")
            XCTAssertEqual(got.chipLabel, "Queue", "\(inputs)")
            XCTAssertEqual(got.accessibilityLabel, "Queue message", "\(inputs)")
            XCTAssertNil(got.notice, "\(inputs): the user chose to wait")
            XCTAssertNil(got.steerBlock, "\(inputs)")
        }
    }

    /// CS-8: the composer steers exactly when #449's row rule would.
    func testTheComposerSteersExactlyWhenTheQueueRowRuleDoes() {
        for inputs in everyInput {
            let got = inputs.decide()
            XCTAssertEqual(got.chipLabel == "Steer", inputs.rowRuleSteers, "chip: \(inputs)")
            if inputs.turnRunning {
                XCTAssertEqual(got.action == .steer, inputs.rowRuleSteers, "action: \(inputs)")
            }
        }
    }

    /// CS-9: what the control says is what it does.
    func testTheLabelAndAccessibilityLabelAlwaysNameTheAction() {
        for inputs in everyInput {
            let got = inputs.decide()
            switch got.action {
            case .steer:
                XCTAssertEqual(got.chipLabel, "Steer", "\(inputs)")
                XCTAssertEqual(got.accessibilityLabel, "Steer message", "\(inputs)")
            case .queue:
                XCTAssertEqual(got.chipLabel, "Queue", "\(inputs)")
                XCTAssertEqual(got.accessibilityLabel, "Queue message", "\(inputs)")
            case .send:
                XCTAssertEqual(got.accessibilityLabel, "Send message", "\(inputs)")
            }
            XCTAssertFalse(got.accessibilityLabel.contains("Steer") && got.action != .steer,
                           "\(inputs): announces Steer without steering")
            let waitsAgainstTheChoice = inputs.turnRunning && !inputs.holdForTurnEnd && got.action == .queue
            XCTAssertEqual(got.notice != nil, waitsAgainstTheChoice,
                           "\(inputs): a chosen Steer that waits says so, and nothing else does")
            XCTAssertEqual(got.steerBlock != nil, waitsAgainstTheChoice, "\(inputs)")
        }
    }

    // MARK: Reading the host's answer (rule)

    /// CS-10
    func testTheHostsAnswerReadsAsSteeredDeliveredOrKeptQueued() {
        let table: [(Bool?, Bool, ComposerSteerOutcome)] = [
            (true, true, .steered), (true, false, .steered),
            (false, true, .keptQueued), (false, false, .delivered),
            (nil, true, .keptQueued), (nil, false, .delivered),
        ]
        for (acknowledged, stillQueued, expected) in table {
            XCTAssertEqual(MessageQueue.composerSteerOutcome(acknowledged: acknowledged, rowStillQueued: stillQueued),
                           expected, "acknowledged=\(String(describing: acknowledged)) queued=\(stillQueued)")
        }
        XCTAssertEqual(MessageQueue.composerSteerNotice(.keptQueued), refusedNotice)
        XCTAssertNil(MessageQueue.composerSteerNotice(.steered))
        XCTAssertNil(MessageQueue.composerSteerNotice(.delivered))
    }

    // MARK: The store, with a stand-in relay

    /// CS-11
    func testComposerSteerAsksTheHostToSteerTheQueuedRow() async throws {
        let store = store()
        let id = try XCTUnwrap(store.enqueueMessage(text: "Use the shorter example", holdForTurnEnd: false))
        var calls: [(String, [String: String])] = []
        let outcome = await store.steerComposerRow(id: id) { method, params in
            calls.append((method, params))
            return QueueActionReply(sent: true)
        }
        XCTAssertEqual(outcome, .steered)
        XCTAssertEqual(calls.map(\.0), ["SteerQueuedMessageNow"])
        XCTAssertEqual(calls.first?.1, ["chatId": "chat-1", "id": id])
        XCTAssertNil(store.queueActionError)
        XCTAssertTrue(store.queueActionsPending.isEmpty)
    }

    /// CS-12: refused by the host; falls back to queued and says so, never Stop and send.
    func testARefusedSteerStaysQueuedSaysSoAndNeverStopsTheTurn() async throws {
        let store = store()
        let id = try XCTUnwrap(store.enqueueMessage(text: "Use the shorter example", holdForTurnEnd: false))
        var methods: [String] = []
        let outcome = await store.steerComposerRow(id: id) { method, _ in
            methods.append(method)
            return QueueActionReply(sent: false)
        }
        XCTAssertEqual(outcome, .keptQueued)
        XCTAssertEqual(methods, ["SteerQueuedMessageNow"], "never SendQueuedMessageNow, which interrupts")
        XCTAssertEqual(store.queue.map(\.id), [id], "the message waits in the queue")
        XCTAssertEqual(store.queueActionError, refusedNotice)
    }

    /// CS-13: the host answers with an error (its agent can't steer after all).
    func testAHostErrorKeepsTheMessageQueuedAndSaysSo() async throws {
        let store = store()
        let id = try XCTUnwrap(store.enqueueMessage(text: "Use the shorter example", holdForTurnEnd: false))
        var methods: [String] = []
        let outcome = await store.steerComposerRow(id: id) { method, _ in
            methods.append(method)
            throw RelayError.rpc("the selected agent cannot accept mid-turn steering")
        }
        XCTAssertEqual(outcome, .keptQueued)
        XCTAssertEqual(methods, ["SteerQueuedMessageNow"])
        XCTAssertEqual(store.queue.map(\.id), [id])
        XCTAssertEqual(store.queueActionError, refusedNotice)
    }

    /// CS-14: offline between the decision and the call.
    func testAnUnreachableHostKeepsTheMessageQueuedAndSaysSo() async throws {
        let store = store()
        let id = try XCTUnwrap(store.enqueueMessage(text: "Use the shorter example", holdForTurnEnd: false))
        let outcome = await store.steerComposerRow(id: id) { _, _ in throw RelayError.hostOffline }
        XCTAssertEqual(outcome, .keptQueued)
        XCTAssertEqual(store.queue.map(\.id), [id])
        XCTAssertEqual(store.queueActionError, refusedNotice)
        XCTAssertTrue(store.queueActionsPending.isEmpty)
    }

    /// CS-15: the turn ended between the tap and the steer, and the host's
    /// queue already sent the row as the next turn.
    func testATurnThatEndedFirstDeliversTheMessageWithoutAnError() async throws {
        let store = store()
        let id = try XCTUnwrap(store.enqueueMessage(text: "Use the shorter example", holdForTurnEnd: false))
        let outcome = await store.steerComposerRow(id: id) { method, _ in
            XCTAssertEqual(method, "SteerQueuedMessageNow")
            // The host's drain took the row; its projection reaches the phone.
            try store.doc.getMovableList(id: "queue").delete(pos: 0, len: 1)
            store.doc.commit()
            store.refreshQueue()
            return QueueActionReply(sent: false)
        }
        XCTAssertEqual(outcome, .delivered)
        XCTAssertTrue(store.queue.isEmpty)
        XCTAssertNil(store.queueActionError, "the message went out; nothing failed")
    }

    /// CS-16: a second tap while the first steer is on its way asks nothing more.
    func testASecondTapWhileTheSteerIsOnItsWayAsksNothingMore() async throws {
        let store = store()
        let id = try XCTUnwrap(store.enqueueMessage(text: "Use the shorter example", holdForTurnEnd: false))
        final class Gate { var resume: CheckedContinuation<Void, Never>?; var methods: [String] = [] }
        let gate = Gate()
        let first = Task { @MainActor in
            await store.steerComposerRow(id: id) { method, _ in
                gate.methods.append(method)
                await withCheckedContinuation { gate.resume = $0 }
                return QueueActionReply(sent: true)
            }
        }
        for _ in 0..<1_000 where gate.resume == nil { await Task.yield() }
        let second = await store.steerComposerRow(id: id) { method, _ in
            gate.methods.append(method)
            return QueueActionReply(sent: true)
        }
        XCTAssertNil(second, "the second tap must not steer the row again")
        XCTAssertEqual(gate.methods, ["SteerQueuedMessageNow"])
        gate.resume?.resume()
        let outcome = await first.value
        XCTAssertEqual(outcome, .steered)
        XCTAssertEqual(gate.methods.count, 1)
    }

    /// CS-17 (guard): rows the host could never steer are never asked about.
    func testRowsThatCannotSteerAreNeverSentToTheHost() async throws {
        let store = store()
        let image = try XCTUnwrap(store.enqueueMessage(text: "Review the diagram",
                                                       attachments: ["uploads/synthetic.png"],
                                                       holdForTurnEnd: false))
        let none = await store.steerComposerRow(id: "no-such-row") { _, _ in
            XCTFail("a missing row must not reach the host")
            return QueueActionReply(sent: true)
        }
        XCTAssertNil(none)
        let withImage = await store.steerComposerRow(id: image) { _, _ in
            XCTFail("a row with attachments must not reach the host")
            return QueueActionReply(sent: true)
        }
        XCTAssertNil(withImage)
        XCTAssertEqual(store.queue.map(\.id), [image])
    }
}
