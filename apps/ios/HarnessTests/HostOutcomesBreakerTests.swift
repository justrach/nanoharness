// The breaker's tests for what the phone says about the host's decisions
// (docs/test-plans/ios-host-outcomes.md, rows HB-*): each kills a mutant the
// first tests let through, or shows a defect the attack pass found. Synthetic
// data only; time is passed in.

import Loro
import XCTest
@testable import Harness

@MainActor
final class HostOutcomesBreakerTests: XCTestCase {
    private let phone = "ios-test"
    private let host = "MacBook Pro"
    private let now: Int64 = 1_000_000

    // MARK: Fixtures

    private func question(_ id: String = "q1", header: String = "Catalog source",
                          options: [String] = ["Space's device", "Local device"]) -> UserInputQuestion {
        UserInputQuestion(id: id, header: header, question: "Which device?", options: options, multiSelect: false)
    }

    private func entry(_ id: String, _ parts: [MessagePart], status: MessageStatus = .complete) -> MessageEntry {
        MessageEntry(id: id, role: .assistant, parts: parts, createdAt: 1, deviceId: "dev-mac", status: status)
    }

    private func ask(_ requestId: String = "req-1", resolved: Bool,
                     questions: [UserInputQuestion]? = nil) -> MessageEntry {
        entry("m-\(requestId)", [
            .text(id: "t0", text: "One decision first:"),
            .input(id: requestId, requestId: requestId, questions: questions ?? [question()], resolved: resolved),
        ])
    }

    private func command(_ id: String, kind: QuestionCommandKind = .answer, by issuer: String? = nil,
                         at issuedAt: Int64, status: String?, resolution: String? = nil,
                         labels: [String] = ["Local device"]) -> LedgerQuestionCommand {
        LedgerQuestionCommand(id: id, kind: kind, requestId: "req-1", issuedBy: issuer ?? phone, issuedAt: issuedAt,
                              expiresAt: 2_000_000, status: status, resolution: resolution,
                              labels: kind == .answer ? labels : [])
    }

    private var phoneConfig: AppConfig {
        AppConfig(edgeURL: URL(string: "http://localhost:1")!, mode: .dev, userId: "host-outcomes-tests",
                  orgId: "tests", deviceId: phone, deviceName: "Test phone")
    }

    /// A chat store holding `entries`; its doc is removed from disk when the test ends.
    private func liveStore(_ entries: [MessageEntry]) -> SessionStore {
        let id = "host-outcomes-\(UUID().uuidString)"
        addTeardownBlock { try? FileManager.default.removeItem(at: DocDisk.chat2URL(for: id)) }
        let store = SessionStore(chatId: id, config: phoneConfig, offline: true)
        store.setEntries(entries)
        return store
    }

    private func ledger(_ store: SessionStore) -> [LedgerQuestionCommand] {
        QuestionOutcomes.commands(in: store.doc.getList(id: "commands").getDeepValue().listValue ?? [])
    }

    /// Whether the workspace opened a direct relay link to `deviceId` (its private client table).
    private func relayOpened(_ workspace: WorkspaceStore, to deviceId: String) throws -> Bool {
        let clients = try XCTUnwrap(Mirror(reflecting: workspace).children
            .first { $0.label == "relayClients" }?.value as? [String: DeviceRelayClient],
            "WorkspaceStore's relay table moved; update this probe")
        return clients[deviceId] != nil
    }

    // MARK: Question outcomes: orderings the vectors don't hold (HB-1..HB-3)

    /// HB-1: two of this device's commands with the same `issuedAt`; the later in the ledger decides.
    func testOnATieTheLaterCommandInTheLedgerDecides() {
        let commands = [command("first", at: 100, status: "rejected", resolution: "synthetic reason"),
                        command("second", at: 100, status: "applied")]
        XCTAssertEqual(QuestionOutcomes.latest(for: "req-1", deviceId: phone, in: commands)?.id, "second")
        XCTAssertEqual(QuestionOutcomes.chipStatus(requestId: "req-1", resolved: true, commands: [
            command("a", kind: .dismiss, by: "dev-mac", at: 100, status: "applied"),
            command("b", at: 100, status: "applied"),
        ], deviceId: phone, deviceName: { _ in nil }), "Answered")
    }

    /// HB-2: an answer to several questions keeps every question's labels, in order.
    func testAnAnswerToSeveralQuestionsKeepsEveryLabel() {
        let rows: [LoroValue] = [.fromJSON([
            "id": "a", "kind": "respondInput", "issuedBy": phone, "issuedAt": 100, "status": "pending",
            "payload": ["kind": "respondInput", "requestId": "req-1",
                        "answers": [["questionId": "q1", "labels": ["Local device"]],
                                    ["questionId": "q2", "labels": ["Nightly", "Weekly"]]]],
        ])]
        XCTAssertEqual(QuestionOutcomes.commands(in: rows).first?.labels, ["Local device", "Nightly", "Weekly"])
    }

    // MARK: What the panel shows for its own send (HB-3..HB-6)

    /// HB-3: once the ledger holds the panel's send, the host's word decides, even in the same millisecond.
    func testTheLedgersWordReplacesThePanelsOwnRecordOfASend() {
        let sentHere = QuestionPanelSend(requestId: "req-1", kind: .answer, at: 100)
        let refused = command("a", at: 100, status: "rejected", resolution: "synthetic reason")
        let got = QuestionOutcomes.shown(requestId: "req-1", sentHere: sentHere, sent: refused, host: host, now: now)
        XCTAssertEqual(got?.phase, .reopen, "a refusal must not keep reading as waiting")
        XCTAssertEqual(got?.detail, "MacBook Pro didn't take your answer: synthetic reason. It's still here to send again.")
        let applied = command("a", at: 150, status: "applied")
        XCTAssertEqual(QuestionOutcomes.shown(requestId: "req-1", sentHere: sentHere, sent: applied,
                                              host: host, now: now)?.phase, .done)
    }

    /// HB-4: a send the ledger doesn't show yet waits, whatever an older command of this device says.
    func testASendTheLedgerDoesntShowYetWaitsOverAnOlderOutcome() {
        let sentHere = QuestionPanelSend(requestId: "req-1", kind: .answer, at: 200)
        let older = command("old", at: 100, status: "rejected", resolution: "synthetic reason")
        let got = QuestionOutcomes.shown(requestId: "req-1", sentHere: sentHere, sent: older, host: host, now: now)
        XCTAssertEqual(got?.phase, .waiting)
        XCTAssertEqual(got?.title, "Waiting for MacBook Pro")
        XCTAssertNil(QuestionOutcomes.shown(requestId: "req-1", sentHere: nil, sent: nil, host: host, now: now))
    }

    /// HB-5: the panel's record of a send to another question never decides this one.
    func testAPanelSendForAnotherQuestionDoesntDecide() {
        let other = QuestionPanelSend(requestId: "req-2", kind: .dismiss, at: 200)
        XCTAssertNil(QuestionOutcomes.shown(requestId: "req-1", sentHere: other, sent: nil, host: host, now: now))
        let applied = command("a", at: 100, status: "applied")
        XCTAssertEqual(QuestionOutcomes.shown(requestId: "req-1", sentHere: other, sent: applied,
                                              host: host, now: now)?.phase, .done)
    }

    /// HB-6 (defect): a send that never reached the ledger (its write failed) read "Waiting" with the
    /// options hidden for as long as the panel lived. It now expires as a ledger row would.
    func testASendThatNeverReachesTheLedgerIsGivenBackAtItsExpiry() {
        let sentHere = QuestionPanelSend(requestId: "req-1", kind: .answer, at: 100)
        XCTAssertEqual(QuestionOutcomes.shown(requestId: "req-1", sentHere: sentHere, sent: nil, host: host,
                                              now: 100 + commandDefaultTtlMs - 1)?.phase, .waiting)
        let expired = QuestionOutcomes.shown(requestId: "req-1", sentHere: sentHere, sent: nil, host: host,
                                             now: 100 + commandDefaultTtlMs)
        XCTAssertEqual(expired?.phase, .reopen)
        XCTAssertEqual(expired?.title, "Expired")
    }

    /// HB-7: an answer given back refills the panel as it was sent: options picked, anything else typed.
    func testAGivenBackAnswerRefillsThePanelAsSent() {
        let q = question()
        XCTAssertEqual(QuestionOutcomes.refill(command("a", at: 1, status: "rejected", labels: ["Local device"]), into: q),
                       .picked(["Local device"]))
        XCTAssertEqual(QuestionOutcomes.refill(command("a", at: 1, status: "rejected", labels: ["The staging one"]), into: q),
                       .typed("The staging one"))
        XCTAssertNil(QuestionOutcomes.refill(command("a", kind: .dismiss, at: 1, status: "rejected"), into: q))
        XCTAssertNil(QuestionOutcomes.refill(command("a", at: 1, status: "rejected", labels: []), into: q))
        XCTAssertNil(QuestionOutcomes.refill(nil, into: q))
    }

    // MARK: Proposals: the phone never answers one, at every layer (HB-8..HB-11)

    private let proposalId = "mcp-proposal-synthetic"

    /// HB-8: the store's last guard sends nothing for a proposal, by prefix or by card.
    func testTheStoreNeverWritesAnAnswerToAProposal() throws {
        let store = liveStore([ask(proposalId, resolved: false)])
        store.respondInput(requestId: proposalId, answers: [UserInputAnswer(questionId: "q1", labels: ["Add"])])
        XCTAssertEqual(ledger(store), [], "the host refuses it; the phone never sends it")
        store.respondInput(requestId: "req-1", answers: [UserInputAnswer(questionId: "q1", labels: ["Local device"])])
        XCTAssertEqual(ledger(store).map(\.requestId), ["req-1"], "an ordinary question is still answered")
    }

    /// HB-9: Cancel question sends nothing for a proposal either.
    func testCancelQuestionNeverDismissesAProposal() throws {
        let store = liveStore([ask(proposalId, resolved: false)])
        let model = AppModel()
        model.workspace = WorkspaceStore(config: phoneConfig, doc: RegistryDoc(deviceId: phone))
        model.dismissInput(chatId: store.chatId, deviceId: "dev-mac", requestId: proposalId, store: store)
        XCTAssertEqual(ledger(store), [])
        XCTAssertFalse(try relayOpened(try XCTUnwrap(model.workspace), to: "dev-mac"))

        // The demo closes a question itself; never a proposal either.
        let demoModel = AppModel()
        let chat = Chat(id: "host-outcomes-demo", deviceId: "dev-mac", title: "Synthetic chat", archived: false,
                        cwd: "/synthetic/project", branch: nil, checkoutId: nil, config: nil, lastMessagePreview: nil,
                        lastMessageAt: nil, createdAt: 1, spaceId: "space-synthetic", lastSeenAt: nil)
        demoModel.demo = DemoDataset(devices: [], spaces: [], chats: [chat], sessions: [:])
        let demoStore = try XCTUnwrap(demoModel.sessionStore(for: chat))
        demoStore.setEntries([ask(proposalId, resolved: false)])
        demoModel.dismissInput(chatId: chat.id, deviceId: chat.deviceId, requestId: proposalId, store: demoStore)
        XCTAssertEqual(QuestionOutcomes.inputPart(proposalId, in: demoStore.entries)?.resolved, false)
    }

    /// HB-10: what the phone sends shows in the store's ledger at once, so the card can follow it.
    func testASentAnswerIsInTheStoresLedgerAtOnce() {
        let store = liveStore([ask(resolved: false)])
        store.respondInput(requestId: "req-1", answers: [UserInputAnswer(questionId: "q1", labels: ["Local device"])])
        XCTAssertEqual(store.questionCommands.map(\.kind), [.answer])
        XCTAssertEqual(store.questionCommands.first?.issuedBy, phone)
        XCTAssertEqual(store.questionCommands.first?.status, "pending")
    }

    /// HB-11: a propose call's text only counts once the call has finished.
    func testAProposeCallsOutputCountsOnlyOnceTheCallFinished() throws {
        let added = "The person added notes-mcp. It is saved in /synthetic/fieldnotes/.mcp.json, for this project."
        let call = RenderToolCall(tag: "unknown", fields: ["name": "mcp__harness__propose_mcp_server",
                                                           RenderToolCall.outputKey: added])
        let entries = [entry("m-proposal", [
            .tool(id: "propose", call: call, isError: false, resolved: false),
            .input(id: proposalId, requestId: proposalId, questions: [question()], resolved: true),
        ])]
        let state = try XCTUnwrap(McpProposalPhone.card(for: proposalId, in: entries, host: host))
        XCTAssertEqual(state.outcome, .unknown, "never added from a call that hasn't finished")
    }

    /// HB-12: with two propose calls in a turn, the one next to the question is its result.
    func testTheProposeCallNearestTheQuestionIsItsResult() {
        func propose(_ id: String, _ text: String) -> MessagePart {
            .tool(id: id, call: RenderToolCall(tag: "unknown", fields: ["name": "propose_mcp_server",
                                                                       RenderToolCall.outputKey: text]),
                  isError: false, resolved: true)
        }
        let declined = "The person chose not to add it, so nothing was added."
        let added = "The person added notes-mcp. It is saved in /synthetic/.mcp.json, for this project."
        let entries = [entry("m", [
            propose("far", added), .text(id: "t1", text: "Then another."), propose("near", declined),
            .input(id: proposalId, requestId: proposalId, questions: [question()], resolved: true),
        ])]
        XCTAssertEqual(McpProposalPhone.result(for: proposalId, in: entries)?.output, declined)
    }

    /// HB-13: a server named empty isn't a server: `mcp____propose_mcp_server` isn't the propose tool.
    func testAnEmptyServerNameIsNotTheProposeTool() {
        XCTAssertFalse(McpProposalPhone.isProposeCall(RenderToolCall(tag: "unknown",
                                                                      fields: ["name": "mcp____propose_mcp_server"])))
        XCTAssertTrue(McpProposalPhone.isProposeCall(RenderToolCall(tag: "unknown",
                                                                     fields: ["name": "mcp__x__propose_mcp_server"])))
    }

    // MARK: Tool outcomes: the kept output (HB-14, HB-15)

    /// HB-14: a long output is kept short and marked cut.
    func testALongOutputIsKeptShortAndMarkedCut() {
        let kept = RenderToolCall.keptOutput("  " + String(repeating: "x", count: 4000) + "\n")
        XCTAssertEqual((kept[RenderToolCall.outputKey] as? String)?.count, RenderToolCall.outputKeepScalars)
        XCTAssertEqual(kept[RenderToolCall.outputTruncatedKey] as? Bool, true)
        let short = RenderToolCall.keptOutput("  [exit code 1]\n")
        XCTAssertEqual(short[RenderToolCall.outputKey] as? String, "[exit code 1]")
        XCTAssertNil(short[RenderToolCall.outputTruncatedKey])
    }

    /// HB-15: a cut output never reads No match, even when what was kept looks like an empty search.
    func testACutOutputIsNeverNoMatch() throws {
        let output = "[exit code 1]" + String(repeating: " ", count: RenderToolCall.outputKeepScalars) + "more"
        let part = try XCTUnwrap(SessionStore.partFrom(.fromJSON([
            "kind": "tool", "id": "t", "isError": true, "output": output,
            "call": ["kind": "exec", "command": "rg beta"],
        ])))
        XCTAssertEqual(ToolOutcomeKind.of(part), .failed)
    }

    // MARK: Defects (HB-16..HB-18)

    /// HB-16 (#423): Cancel question reaches the host once, through the chat's command ledger as this
    /// phone. It is never also sent as a direct `QueueCommand`: that call named no device, so the host
    /// refused it and the refusal was dropped; where it was let through (a cloud sandbox host), it ran
    /// as a second, host-attributed dismissal of the same question.
    func testCancelQuestionGoesOnceThroughTheLedgerAndNeverAsADirectCall() throws {
        let store = liveStore([ask(resolved: false)])
        let model = AppModel()
        model.workspace = WorkspaceStore(config: phoneConfig, doc: RegistryDoc(deviceId: phone))
        model.dismissInput(chatId: store.chatId, deviceId: "dev-mac", requestId: "req-1", store: store)
        let sent = ledger(store)
        XCTAssertEqual(sent.map(\.kind), [.dismiss])
        XCTAssertEqual(sent.first?.issuedBy, phone, "the host reads who asked from the ledger row")
        XCTAssertEqual(sent.first?.status, "pending")
        XCTAssertEqual(store.questionCommands, sent, "the panel's card follows it at once")
        XCTAssertFalse(try relayOpened(try XCTUnwrap(model.workspace), to: "dev-mac"),
                       "no second, unattributed route to the host")
    }

    /// HB-17: on an iPhone Duo the tool strip says what each call's outcome was, as its VoiceOver
    /// label (the desktop's summary) does: a blocked call and an empty search aren't failures.
    func testTheDuoToolStripCountsBlockedAndNoMatchApartFromFailures() throws {
        func exec(_ command: String, _ output: String) throws -> ToolItem {
            let part = try XCTUnwrap(SessionStore.partFrom(.fromJSON([
                "kind": "tool", "id": command, "isError": true, "output": output,
                "call": ["kind": "exec", "command": command],
            ])))
            guard case .tool(_, let call, let isError, let resolved) = part else { throw XCTSkip("\(part)") }
            return ToolItem(call: call, isError: isError, resolved: resolved)
        }
        let tools = [
            try exec("sed -n '1,1p' sample.txt", "orchestrator Phase 1 planning is read-only."),
            try exec("grep -nF -- beta sample.txt", "[exit code 1]"),
            try exec("cat missing.txt", "cat: missing.txt: No such file or directory\n[exit code 1]"),
        ]
        XCTAssertEqual(toolGroupSummary(tools), "Ran 3 commands · 1 blocked · 1 no match · 1 failed")
        let chips = ToolChips.chips(tools)
        XCTAssertEqual(chips.map(\.label), ["3 runs", "1 blocked", "1 no match", "1 failed"])
        XCTAssertEqual(chips.filter(\.failed).map(\.label), ["1 failed"], "only a failure is drawn in danger")
    }

    /// HB-18: the Duo's Inspect terminal says "blocked" and "no match" too, and "failed" only for a failure.
    func testTheDuoInspectTerminalNamesEachOutcome() throws {
        func exec(_ id: String, _ command: String, _ output: String) throws -> MessagePart {
            try XCTUnwrap(SessionStore.partFrom(.fromJSON([
                "kind": "tool", "id": id, "isError": true, "output": output,
                "call": ["kind": "exec", "command": command],
            ])))
        }
        let model = InspectModel.build([entry("m", [
            try exec("b", "sed -n '1,1p' sample.txt", "orchestrator Phase 1 planning is read-only."),
            try exec("n", "grep -nF -- beta sample.txt", "[exit code 1]"),
            try exec("f", "cat missing.txt", "cat: missing.txt: No such file or directory\n[exit code 1]"),
        ])], source: LiveInspectSource())
        XCTAssertEqual(model.commands.map(\.failed), [false, false, true])
        XCTAssertEqual(model.commands.map(\.outcome), [.blocked, .noMatch, .failed])
    }
}
