// Unit and view-model tests for what the phone says about the host's decisions
// (docs/test-plans/ios-host-outcomes.md): the orderings and stored data the
// shared vectors can't hold. Synthetic data only; time is passed in.

import Loro
import XCTest
@testable import Harness

@MainActor
final class HostOutcomesTests: XCTestCase {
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

    private func ask(_ requestId: String = "req-1", resolved: Bool) -> MessageEntry {
        entry("m-\(requestId)", [
            .text(id: "t0", text: "One decision first:"),
            .input(id: requestId, requestId: requestId, questions: [question()], resolved: resolved),
        ])
    }

    /// A ledger row as the doc holds it.
    private func row(_ id: String, kind: String = "respondInput", requestId: String = "req-1",
                     by issuer: String? = nil, at issuedAt: Int64 = 100, expiresAt: Int64? = 2_000_000,
                     status: String? = "pending", resolution: String? = nil,
                     labels: [String] = ["Local device"]) -> LoroValue {
        var payload: [String: Any] = ["kind": kind, "requestId": requestId]
        if kind == "respondInput" { payload["answers"] = [["questionId": "q1", "labels": labels]] }
        var map: [String: Any] = ["id": id, "kind": kind, "payload": payload,
                                  "issuedBy": issuer ?? phone, "issuedAt": issuedAt]
        if let expiresAt { map["expiresAt"] = expiresAt }
        if let status { map["status"] = status }
        if let resolution { map["resolution"] = resolution }
        return .fromJSON(map)
    }

    private func card(_ entries: [MessageEntry], _ ledger: [LoroValue], requestId: String = "req-1",
                      at time: Int64? = nil) -> QuestionOutcome? {
        QuestionOutcomes.card(requestId: requestId, entries: entries, ledger: ledger,
                              deviceId: phone, host: host, now: time ?? now)
    }

    // MARK: Question outcomes: orderings (QO-7..QO-14)

    func testAnAnswerReadsAsWaitingUntilTheHostConfirmsIt() {
        let got = card([ask(resolved: false)], [row("a")])
        XCTAssertEqual(got?.phase, .waiting)
        XCTAssertEqual(got?.title, "Waiting for MacBook Pro")
    }

    func testTheHostsOutcomeArrivingBeforeTheTranscriptCatchesUpReadsAsAnswered() {
        // Applied in the ledger while the question part is still open: done, never reopened.
        let got = card([ask(resolved: false)], [row("a", status: "applied")])
        XCTAssertEqual(got?.phase, .done)
        XCTAssertEqual(got?.title, "Answered")
    }

    func testTheQuestionClosingBeforeTheHostsStatusArrivesIsNotSuccess() {
        let got = card([ask(resolved: true)], [row("a", status: "pending")])
        XCTAssertEqual(got?.phase, .waiting)
    }

    func testTwoDevicesAnswerAndThisOneLoses() {
        let ledger = [row("host", by: "dev-mac", at: 100, status: "applied"),
                      row("mine", at: 101, status: "rejected", resolution: "no pending input request")]
        let got = card([ask(resolved: true)], ledger)
        XCTAssertEqual(got?.phase, .closed)
        XCTAssertEqual(got?.detail, "The question closed on MacBook Pro before your answer was used.")
        XCTAssertEqual(QuestionOutcomes.chipStatus(requestId: "req-1", resolved: true,
                                                   commands: QuestionOutcomes.commands(in: ledger),
                                                   deviceId: phone, deviceName: { $0 == "dev-mac" ? "MacBook Pro" : nil }),
                       "Answered on MacBook Pro")
    }

    func testAnAnswerSentOfflineAfterTheHostMovedOnReadsAsClosed() {
        // Written while offline, synced after its expiry; the host never took it.
        let got = card([ask(resolved: true)], [row("a", expiresAt: 500_000, status: "pending")])
        XCTAssertEqual(got?.phase, .closed)
    }

    func testAnAnswerSentOfflineThatExpiredWhileTheQuestionIsOpenIsGivenBack() {
        let ledger = [row("a", expiresAt: 500_000, status: "pending", labels: ["Local device"])]
        let got = card([ask(resolved: false)], ledger)
        XCTAssertEqual(got?.phase, .reopen)
        XCTAssertEqual(QuestionOutcomes.latest(for: "req-1", deviceId: phone,
                                               in: QuestionOutcomes.commands(in: ledger))?.labels,
                       ["Local device"], "the answer given back is the one sent")
    }

    func testATurnThatEndsWithTheQuestionUnansweredHasNoAnswerCardAndAClosedChip() {
        XCTAssertNil(card([ask(resolved: true)], []))
        XCTAssertEqual(QuestionOutcomes.chipStatus(requestId: "req-1", resolved: true, commands: [],
                                                   deviceId: phone, deviceName: { _ in nil }),
                       "Closed")
    }

    func testTheNewestAnswerFromThisDeviceDecides() {
        let ledger = [row("first", at: 100, status: "rejected", resolution: "synthetic reason"),
                      row("second", at: 200, status: "pending")]
        XCTAssertEqual(card([ask(resolved: false)], ledger)?.phase, .waiting)
        let reversed = [row("second", at: 200, status: "applied"),
                        row("first", at: 100, status: "rejected")]
        XCTAssertEqual(card([ask(resolved: false)], reversed)?.phase, .done, "newest by issuedAt, not list order")
    }

    func testAnotherRequestsCommandsDontDecide() {
        XCTAssertNil(card([ask(resolved: false)], [row("a", requestId: "req-2", status: "applied")]))
    }

    func testAProposalNeverGetsAnAnswerCard() {
        // An older phone answered a proposal; the host refused it in its other-device words.
        let requestId = "mcp-proposal-synthetic"
        let ledger = [row("a", requestId: requestId, status: "rejected",
                          resolution: "An MCP server can only be added from CodeGraff on the computer the agent runs on. Answer it there.",
                          labels: ["Add"])]
        XCTAssertNil(card([ask(requestId, resolved: false)], ledger, requestId: requestId),
                     "the proposal card shows instead; nothing offers to send Add again")
    }

    func testAnAnswerCardSurvivesARestartBecauseItIsReadFromTheDoc() throws {
        // State stays put: the card comes from the synced ledger, not from memory.
        let doc = LoroDoc()
        let list = doc.getList(id: "commands")
        let map = try list.pushContainer(child: LoroMap())
        try map.insert(key: "id", v: "a")
        try map.insert(key: "kind", v: "respondInput")
        try map.insert(key: "payload", v: LoroValue.fromJSON(["kind": "respondInput", "requestId": "req-1",
                                                              "answers": [["questionId": "q1", "labels": ["Local device"]]]]))
        try map.insert(key: "issuedBy", v: phone)
        try map.insert(key: "issuedAt", v: Int64(100))
        try map.insert(key: "expiresAt", v: Int64(2_000_000))
        try map.insert(key: "status", v: "rejected")
        try map.insert(key: "resolution", v: "synthetic reason")
        doc.commit()
        let restored = LoroDoc()
        _ = try restored.importWith(bytes: doc.export(mode: .snapshot), origin: "remote")
        let ledger = restored.getList(id: "commands").getDeepValue().listValue ?? []
        let got = card([ask(resolved: false)], ledger)
        XCTAssertEqual(got?.phase, .reopen)
        XCTAssertEqual(got?.detail, "MacBook Pro didn't take your answer: synthetic reason. It's still here to send again.")
    }

    func testTheCardReadsAsOneSentenceToVoiceOver() {
        let outcome = QuestionOutcomes.outcome(
            for: LedgerQuestionCommand(id: "a", kind: .answer, requestId: "req-1", issuedBy: phone, issuedAt: 100,
                                       expiresAt: nil, status: "pending", resolution: nil, labels: ["A"]),
            questionOpen: true, host: host, now: now)
        XCTAssertEqual(outcome.accessibilityLabel, "Waiting for MacBook Pro. MacBook Pro hasn't confirmed your answer yet.")
    }

    // MARK: Stored and relayed data (DC-1..DC-4)

    func testAStoredQuestionWithoutTheNewFieldsDecodesAndIsAnsweredAsBefore() throws {
        let part = try XCTUnwrap(SessionStore.partFrom(.fromJSON([
            "kind": "input", "id": "req-old", "resolved": false,
            "questions": [["id": "q1", "header": "Approach", "question": "Which one?", "options": ["A", "B"]]],
        ])))
        guard case .input(_, let requestId, let questions, _) = part else { return XCTFail("\(part)") }
        XCTAssertEqual(questions.count, 1)
        XCTAssertNil(McpProposalPhone.proposal(in: questions[0]))
        XCTAssertTrue(McpProposalPhone.phoneCanAnswer(requestId: requestId, questions: questions))
    }

    func testARelayedProposalDecodesWithItsCard() throws {
        let part = try XCTUnwrap(SessionStore.partFrom(.fromJSON([
            "kind": "input", "id": "mcp-proposal-synthetic", "resolved": false,
            "questions": [["id": "mcp-proposal", "header": "Add an MCP server?", "question": "**notes-mcp**",
                           "options": ["Add", "Don't add"], "requiresHumanUi": true, "futureField": ["x": 1],
                           "mcpProposal": ["scope": "project", "servers": [["name": "notes-mcp", "transport": "stdio", "command": "npx"]],
                                           "reason": "To keep the synthetic field notes in one place."]]],
        ])))
        guard case .input(_, let requestId, let questions, _) = part else { return XCTFail("\(part)") }
        XCTAssertEqual(questions.first?.options, ["Add", "Don't add"], "a newer host's extra fields don't drop the question")
        XCTAssertEqual(McpProposalPhone.proposal(in: questions[0])?.servers, ["notes-mcp"])
        XCTAssertFalse(McpProposalPhone.phoneCanAnswer(requestId: requestId, questions: questions))
    }

    func testAStoredToolErrorWithoutItsOutputIsAFailureNotABlock() throws {
        let part = try XCTUnwrap(SessionStore.partFrom(.fromJSON([
            "kind": "tool", "id": "t", "isError": true, "call": ["kind": "exec", "command": "grep -nF -- beta a.txt"],
        ])))
        XCTAssertEqual(ToolOutcomeKind.of(part), .failed)
    }

    func testARelayedToolOutputIsKeptForItsOutcome() throws {
        let part = try XCTUnwrap(SessionStore.partFrom(.fromJSON([
            "kind": "tool", "id": "t", "isError": true, "output": "[exit code 1]",
            "call": ["kind": "exec", "command": "rg beta"],
        ])))
        XCTAssertEqual(ToolOutcomeKind.of(part), .noMatch)
    }

    // MARK: MCP proposals: the phone's card (MP-6..MP-11)

    private let proposalId = "mcp-proposal-synthetic"

    private func proposalQuestion() throws -> UserInputQuestion {
        let json: [String: Any] = [
            "id": "mcp-proposal", "header": "Add an MCP server?", "question": "**notes-mcp**",
            "options": ["Add", "Don't add"], "requiresHumanUi": true,
            "mcpProposal": ["scope": "project", "savedTo": "/synthetic/fieldnotes/.mcp.json",
                            "servers": [["name": "notes-mcp", "transport": "stdio", "command": "npx"]],
                            "reason": "To keep the synthetic field notes in one place."],
        ]
        return try JSONDecoder().decode(UserInputQuestion.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func proposeTool(output: String?, isError: Bool = false) throws -> MessagePart {
        var json: [String: Any] = ["kind": "tool", "id": "propose",
                                   "call": ["kind": "unknown", "name": "mcp__harness__propose_mcp_server"]]
        if let output { json["output"] = output; json["isError"] = isError }
        return try XCTUnwrap(SessionStore.partFrom(.fromJSON(json)))
    }

    private func proposalTurn(resolved: Bool, output: String?) throws -> [MessageEntry] {
        // The agent's tool call starts first; the engine's question follows it in the same entry.
        [entry("m-proposal", [
            .text(id: "t0", text: "A notes server would help here."),
            try proposeTool(output: output),
            .input(id: proposalId, requestId: proposalId, questions: [try proposalQuestion()], resolved: resolved),
        ], status: resolved ? .complete : .streaming)]
    }

    func testQuickApproveNeverAnswersAProposal() throws {
        XCTAssertNil(QuickActions.approval([try proposalQuestion()]),
                     "Approve would answer Add, the first option")
        XCTAssertNotNil(QuickActions.approval([question()]), "an ordinary question keeps Approve")
    }

    func testAnOpenProposalIsAReadOnlyCardNamingTheHost() throws {
        let state = try XCTUnwrap(McpProposalPhone.card(for: proposalId, in: try proposalTurn(resolved: false, output: nil), host: host))
        XCTAssertEqual(state.outcome, .waiting)
        XCTAssertEqual(state.summary?.servers, ["notes-mcp"])
        XCTAssertEqual(state.status, "Waiting for an answer on MacBook Pro")
        XCTAssertEqual(state.hostOnly, "Only MacBook Pro can add this server, because adding it runs a program on that computer. Answer it there.")
        XCTAssertEqual(state.accessibilityLabel,
                       "Add an MCP server? notes-mcp. Waiting for an answer on MacBook Pro. Only MacBook Pro can add this server, because adding it runs a program on that computer. Answer it there.")
    }

    func testAProposalDecidedOnTheHostWhileTheCardIsOpenShowsTheOutcome() throws {
        let before = try XCTUnwrap(McpProposalPhone.card(for: proposalId, in: try proposalTurn(resolved: false, output: nil), host: host))
        XCTAssertEqual(before.outcome, .waiting)
        let declined = "The person chose not to add it, so nothing was added. Don't propose it again unless they ask for it."
        let after = try XCTUnwrap(McpProposalPhone.card(for: proposalId, in: try proposalTurn(resolved: true, output: declined), host: host))
        XCTAssertEqual(after.outcome, .declined)
        XCTAssertEqual(after.status, "Not added: declined on MacBook Pro")
        XCTAssertEqual(after.hostOnly, "", "once decided, there is nothing left to answer there")
        XCTAssertEqual(after.accessibilityLabel, "Add an MCP server? notes-mcp. Not added: declined on MacBook Pro.")
    }

    func testAProposalClosedWithNoResultSaysSoAndNeverAdded() throws {
        let state = try XCTUnwrap(McpProposalPhone.card(for: proposalId, in: try proposalTurn(resolved: true, output: nil), host: host))
        XCTAssertEqual(state.outcome, .unknown)
        XCTAssertEqual(state.status, "Closed on MacBook Pro. Check there whether it was added.")
        XCTAssertEqual(state.accessibilityLabel, "Add an MCP server? notes-mcp. Closed on MacBook Pro. Check there whether it was added.")
    }

    func testTheProposeResultIsFoundBeforeOrAfterTheQuestion() throws {
        let added = "The person added notes-mcp. It is saved in /synthetic/fieldnotes/.mcp.json, for this project."
        let before = try proposalTurn(resolved: true, output: added)
        XCTAssertEqual(McpProposalPhone.result(for: proposalId, in: before)?.output, added)
        var after = before
        after[0].parts = [after[0].parts[0], after[0].parts[2], after[0].parts[1]]
        XCTAssertEqual(McpProposalPhone.result(for: proposalId, in: after)?.output, added)
        let elsewhere = [entry("other", [try proposeTool(output: added)]),
                         entry("m-proposal", [.input(id: proposalId, requestId: proposalId,
                                                     questions: [try proposalQuestion()], resolved: true)])]
        XCTAssertNil(McpProposalPhone.result(for: proposalId, in: elsewhere), "another turn's call isn't this question's")
    }

    func testAnOrdinaryQuestionHasNoProposalCard() {
        XCTAssertNil(McpProposalPhone.card(for: "req-1", in: [ask(resolved: false)], host: host))
    }

    func testAProposalWithoutItsCardFieldIsStillReadOnly() {
        // An older host: no `mcpProposal`, but the engine still routes by the request id.
        let entries = [ask(proposalId, resolved: false)]
        let state = McpProposalPhone.card(for: proposalId, in: entries, host: host)
        XCTAssertNotNil(state)
        XCTAssertNil(state?.summary)
        XCTAssertEqual(state?.status, "Waiting for an answer on MacBook Pro")
    }
}
