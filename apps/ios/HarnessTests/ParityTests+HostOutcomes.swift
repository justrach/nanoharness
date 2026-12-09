// The phone's runner for what the host decides (docs/test-plans/ios-host-outcomes.md):
// apps/parity/vectors/question-outcomes.json and mcp-proposal-phone.json, which the desktop
// also runs (apps/nano/src/parity_host_outcomes.zig), and the desktop's own vectors the phone
// must agree with: protocol/desktop/rules.json (tool rows) and theme.json (Codegraff roles).
// An extension of ParityTests so parity.yml's `-only-testing:HarnessTests/ParityTests` runs it.

import Loro
import XCTest
@testable import Harness

private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()  // apps/ios
    .deletingLastPathComponent().deletingLastPathComponent()  // repo root

private func hostVector(_ path: String) throws -> [String: Any] {
    let data = try Data(contentsOf: repositoryRoot.appendingPathComponent(path))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], path)
}

private func hostRows(_ object: [String: Any], _ key: String) throws -> [[String: Any]] {
    try XCTUnwrap(object[key] as? [[String: Any]], key)
}

private func text(_ value: Any?) -> String? { value as? String }

private func int64(_ value: Any?) -> Int64? { (value as? NSNumber)?.int64Value }

/// A tool part as the doc carries it, through the phone's own decoding.
private func toolPart(_ call: Any, isError: Bool, output: Any?) throws -> MessagePart {
    var json: [String: Any] = ["kind": "tool", "id": "t", "call": call, "isError": isError]
    if let output, !(output is NSNull) { json["output"] = output }
    return try XCTUnwrap(SessionStore.partFrom(.fromJSON(json)), "\(call)")
}

/// The row the transcript builds from a tool part. If the implementation moves
/// a tool's output out of `RenderToolCall`, change this pattern, not the assertions.
private func toolItem(_ part: MessagePart) throws -> ToolItem {
    guard case .tool(_, let call, let isError, let resolved) = part else {
        XCTFail("not a tool part: \(part)")
        throw CocoaError(.coderValueNotFound)
    }
    return ToolItem(call: call, isError: isError, resolved: resolved)
}

extension ParityTests {
    // MARK: Question outcomes (QO-1..QO-6)

    private func ledgerCommand(_ c: [String: Any]) throws -> LedgerQuestionCommand {
        let command = try XCTUnwrap(c["command"] as? [String: Any])
        return LedgerQuestionCommand(
            id: "synthetic-command",
            kind: command["kind"] as? String == "dismiss" ? .dismiss : .answer,
            requestId: "synthetic-request",
            issuedBy: "ios-test",
            issuedAt: 100,
            expiresAt: int64(command["expiresAt"]),
            status: text(command["status"]),
            resolution: text(command["resolution"]),
            labels: command["kind"] as? String == "dismiss" ? [] : ["Local device"])
    }

    func testHostOutcomesAnAnswerReadsAsTheHostSaid() throws {
        let vector = try hostVector("apps/parity/vectors/question-outcomes.json")
        for c in try hostRows(vector, "outcomes") {
            let name = c["name"] as? String ?? "?"
            let expect = try XCTUnwrap(c["expect"] as? [String: String], name)
            let got = QuestionOutcomes.outcome(for: try ledgerCommand(c),
                                               questionOpen: c["open"] as? Bool ?? true,
                                               host: c["host"] as? String ?? "",
                                               now: int64(c["now"]) ?? 0)
            XCTAssertEqual(got.phase.rawValue, expect["phase"], name)
            XCTAssertEqual(got.title, expect["title"], name)
            XCTAssertEqual(got.detail, expect["detail"], name)
        }
    }

    func testHostOutcomesNoUnconfirmedOrUnknownStatusReadsAsDone() throws {
        // Design rule 8: never show success for an outcome that is unknown.
        for status in [nil, "pending", "", "accepted", "APPLIED", "applied ", "done", "ok", "success"] as [String?] {
            for open in [true, false] {
                let command = LedgerQuestionCommand(id: "c", kind: .answer, requestId: "r", issuedBy: "ios-test",
                                                    issuedAt: 100, expiresAt: nil, status: status,
                                                    resolution: nil, labels: ["A"])
                let got = QuestionOutcomes.outcome(for: command, questionOpen: open, host: "MacBook Pro", now: 0)
                XCTAssertNotEqual(got.phase, .done, "\(String(describing: status)) open=\(open)")
                XCTAssertFalse(got.title.localizedCaseInsensitiveContains("answered"), "\(String(describing: status))")
            }
        }
    }

    func testHostOutcomesTheLedgerReadsAnswersAndDismissalsOnly() throws {
        let ledger = try XCTUnwrap(try hostVector("apps/parity/vectors/question-outcomes.json")["ledger"] as? [String: Any])
        let rows = try XCTUnwrap(ledger["rows"] as? [Any]).map { LoroValue.fromJSON($0) }
        let got = QuestionOutcomes.commands(in: rows)
        let expect = try hostRows(ledger, "expect")
        XCTAssertEqual(got.map(\.id), expect.compactMap { $0["id"] as? String })
        for (g, e) in zip(got, expect) {
            XCTAssertEqual(g.kind.rawValue, e["kind"] as? String, g.id)
            XCTAssertEqual(g.requestId, e["requestId"] as? String, g.id)
            XCTAssertEqual(g.issuedBy, e["issuedBy"] as? String, g.id)
            XCTAssertEqual(g.issuedAt, int64(e["issuedAt"]), g.id)
            XCTAssertEqual(g.expiresAt, int64(e["expiresAt"]), g.id)
            XCTAssertEqual(g.status, text(e["status"]), g.id)
            XCTAssertEqual(g.resolution, text(e["resolution"]), g.id)
            XCTAssertEqual(g.labels, e["labels"] as? [String], g.id)
        }
        for c in try hostRows(ledger, "latest") {
            let found = QuestionOutcomes.latest(for: c["requestId"] as! String, deviceId: c["deviceId"] as! String, in: got)
            XCTAssertEqual(found?.id, text(c["expect"]), c["name"] as? String ?? "?")
        }
    }

    func testHostOutcomesTheQuestionChipSaysWhoAnswered() throws {
        let chip = try XCTUnwrap(try hostVector("apps/parity/vectors/question-outcomes.json")["chip"] as? [String: Any])
        let names = try XCTUnwrap(chip["deviceNames"] as? [String: String])
        let deviceId = try XCTUnwrap(chip["deviceId"] as? String)
        for c in try hostRows(chip, "cases") {
            let ledger = (c["ledger"] as? [Any] ?? []).map { LoroValue.fromJSON($0) }
            let got = QuestionOutcomes.chipStatus(requestId: c["requestId"] as! String,
                                                  resolved: c["resolved"] as! Bool,
                                                  commands: QuestionOutcomes.commands(in: ledger),
                                                  deviceId: deviceId,
                                                  deviceName: { names[$0] })
            XCTAssertEqual(got, c["expect"] as? String, c["name"] as? String ?? "?")
        }
    }

    // MARK: MCP server proposals (MP-1..MP-5)

    private func hostQuestion(_ json: Any) throws -> UserInputQuestion {
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(UserInputQuestion.self, from: data)
    }

    func testHostOutcomesAProposalIsNeverAnsweredFromThePhone() throws {
        let vector = try hostVector("apps/parity/vectors/mcp-proposal-phone.json")
        XCTAssertEqual(McpProposalPhone.requestPrefix, vector["requestPrefix"] as? String)
        for c in try hostRows(vector, "card") {
            let name = c["name"] as? String ?? "?"
            let q = try hostQuestion(try XCTUnwrap(c["question"]))
            let requestId = try XCTUnwrap(c["requestId"] as? String)
            XCTAssertEqual(McpProposalPhone.proposal(in: q) != nil, c["card"] as? Bool, name)
            XCTAssertEqual(McpProposalPhone.phoneCanAnswer(requestId: requestId, questions: [q]),
                           c["phoneCanAnswer"] as? Bool, name)
            if let summary = c["summary"] as? [String: Any] {
                let got = try XCTUnwrap(McpProposalPhone.proposal(in: q), name)
                XCTAssertEqual(got.servers, summary["servers"] as? [String], name)
                XCTAssertEqual(got.scope, text(summary["scope"]), name)
                XCTAssertEqual(got.savedTo, text(summary["savedTo"]), name)
                XCTAssertEqual(got.reason, text(summary["reason"]), name)
            }
        }
    }

    func testHostOutcomesTheProposeToolIsFoundByItsName() throws {
        let vector = try hostVector("apps/parity/vectors/mcp-proposal-phone.json")
        for c in try hostRows(vector, "proposeCalls") {
            guard case .tool(_, let call, _, _) = try toolPart(try XCTUnwrap(c["call"]), isError: false, output: nil) else {
                return XCTFail("\(c)")
            }
            XCTAssertEqual(McpProposalPhone.isProposeCall(call), c["isPropose"] as? Bool, "\(c["call"] ?? "")")
        }
    }

    func testHostOutcomesAProposalShowsTheHostsOutcome() throws {
        let vector = try hostVector("apps/parity/vectors/mcp-proposal-phone.json")
        let propose = try hostVector("protocol/desktop/mcp-propose.json")
        let replies = Dictionary(uniqueKeysWithValues: try hostRows(propose, "replies").map { ($0["name"] as! String, $0) })
        for c in try hostRows(vector, "outcomes") {
            let name = c["name"] as? String ?? "?"
            var output = text(c["output"])
            var isError = c["isError"] as? Bool ?? false
            if let reply = text(c["reply"]) {
                let r = try XCTUnwrap(replies[reply], "no reply named \(reply) in mcp-propose.json")
                output = r["toolText"] as? String
                isError = r["isError"] as? Bool ?? false
            }
            let got = McpProposalPhone.outcome(questionOpen: c["open"] as! Bool, toolOutput: output, toolIsError: isError)
            XCTAssertEqual(got.rawValue, c["expect"] as? String, name)
        }
    }

    func testHostOutcomesTheProposalCardsWordsNameTheHost() throws {
        let vector = try hostVector("apps/parity/vectors/mcp-proposal-phone.json")
        let words = try XCTUnwrap(vector["words"] as? [String: String])
        for outcome in [McpProposalOutcome.waiting, .added, .declined, .timedOut, .withdrawn, .failed, .unknown] {
            let want = try XCTUnwrap(words[outcome.rawValue], outcome.rawValue)
                .replacingOccurrences(of: "{host}", with: "MacBook Pro")
            XCTAssertEqual(McpProposalPhone.status(outcome, host: "MacBook Pro"), want, outcome.rawValue)
        }
        XCTAssertEqual(McpProposalPhone.hostOnly(host: "MacBook Pro"),
                       words["hostOnly"]?.replacingOccurrences(of: "{host}", with: "MacBook Pro"))
        // Plain copy: no em dash, and the host is named in every line that is about it.
        for line in words.values {
            XCTAssertFalse(line.contains("\u{2014}"), line)
        }
        // The card's title is the desktop's question header.
        XCTAssertEqual(try hostVector("protocol/desktop/mcp-propose.json")["header"] as? String, "Add an MCP server?")
    }

    // MARK: Tool rows (TR-1..TR-5): protocol/desktop/rules.json, which the desktop runs too

    func testHostOutcomesToolChipsReadAsTheDesktopVectorSays() throws {
        let rules = try hostVector("protocol/desktop/rules.json")
        for c in try hostRows(rules, "toolChip") {
            let item = try toolItem(try toolPart(try XCTUnwrap(c["call"]), isError: false, output: nil))
            let expect = try XCTUnwrap(c["expect"] as? [String: String])
            XCTAssertEqual(item.call.chipLabel, expect["label"], "label: \(c["call"] ?? "")")
            XCTAssertEqual(item.call.chipDetail, expect["detail"], "detail: \(c["call"] ?? "")")
        }
    }

    func testHostOutcomesToolGroupSummariesReadAsTheDesktopVectorSays() throws {
        let rules = try hostVector("protocol/desktop/rules.json")
        for c in try hostRows(rules, "toolGroupSummary") {
            let tools = try (c["tools"] as? [[String: Any]] ?? []).map {
                try toolItem(try toolPart(try XCTUnwrap($0["call"]), isError: $0["isError"] as? Bool ?? false,
                                          output: $0["output"]))
            }
            XCTAssertEqual(toolGroupSummary(tools), c["expect"] as? String, "\(c["tools"] ?? "")")
        }
    }

    func testHostOutcomesAToolCallsOutcomeIsClassifiedAsTheDesktopVectorSays() throws {
        let rules = try hostVector("protocol/desktop/rules.json")
        for c in try hostRows(rules, "toolOutcome") {
            let part = try toolPart(try XCTUnwrap(c["call"]), isError: c["isError"] as? Bool ?? false, output: c["output"])
            XCTAssertEqual(ToolOutcomeKind.of(part).rawValue, c["expect"] as? String, c["name"] as? String ?? "?")
        }
    }

    func testHostOutcomesAToolRowsStatusWordAndToneMatchTheDesktop() throws {
        let rules = try hostVector("protocol/desktop/rules.json")
        let words = try XCTUnwrap(rules["toolStatusWords"] as? [String: String])
        let tones = try XCTUnwrap(rules["toolStatusTones"] as? [String: String])
        XCTAssertEqual(ToolOutcomeKind.runningWord, words["running"])
        for kind in ToolOutcomeKind.allCases {
            XCTAssertEqual(kind.statusWord, words[kind.rawValue], kind.rawValue)
            XCTAssertEqual(kind.isDanger, tones[kind.rawValue] == "danger", kind.rawValue)
        }
    }

    // MARK: Codegraff palette (TH-1, TH-2)

    func testHostOutcomesCodegraffRolesMatchTheDesktopThemeVector() throws {
        let theme = try hostVector("protocol/desktop/theme.json")
        let ios = try hostVector("apps/ios/Harness/Theme/themes.json")
        let variants = (ios["families"] as? [[String: Any]] ?? []).flatMap { $0["variants"] as? [[String: Any]] ?? [] }
        var drift: [String] = []
        for desktop in try hostRows(theme, "variants") {
            let id = try XCTUnwrap(desktop["id"] as? String)
            let phone = try XCTUnwrap(variants.first { $0["id"] as? String == id }, id)
            let colors = phone["colors"] as? [String: String] ?? [:]
            for (role, want) in desktop["colors"] as? [String: String] ?? [:]
            where colors[role]?.lowercased() != want.lowercased() {
                drift.append("\(id) colors.\(role): desktop \(want), phone \(colors[role] ?? "none")")
            }
            let accent = phone["accent"] as? [String: Any] ?? [:]
            let wantAccent = desktop["accent"] as? [String: Any] ?? [:]
            for role in ["primary", "wash"] where (accent[role] as? String)?.lowercased() != (wantAccent[role] as? String)?.lowercased() {
                drift.append("\(id) accent.\(role): desktop \(wantAccent[role] ?? ""), phone \(accent[role] ?? "none")")
            }
            if (accent["glyph"] as? [String])?.map({ $0.lowercased() }) != (wantAccent["glyph"] as? [String])?.map({ $0.lowercased() }) {
                drift.append("\(id) accent.glyph: desktop \(wantAccent["glyph"] ?? ""), phone \(accent["glyph"] ?? "none")")
            }
            let ansi = (phone["terminal"] as? [String: Any])?["ansi"] as? [String] ?? []
            for (i, want) in (desktop["ansi"] as? [String] ?? []).enumerated()
            where i >= ansi.count || ansi[i].lowercased() != want.lowercased() {
                drift.append("\(id) ansi[\(i)]: desktop \(want), phone \(i < ansi.count ? ansi[i] : "none")")
            }
        }
        XCTAssertEqual(drift, [], drift.joined(separator: "\n"))
    }

    func testHostOutcomesCodegraffVariantsMatchTheDesktopCatalog() throws {
        // Every role the phone's catalog holds for the Codegraff variants, against the desktop's
        // own catalog (apps/nano/themes.json, which theme.json pins). `source` and the surface
        // treatment are the phone's own (plan, open question Q6).
        let desktop = try hostVector("apps/nano/themes.json")
        let ios = try hostVector("apps/ios/Harness/Theme/themes.json")
        func variants(_ root: [String: Any]) -> [String: [String: Any]] {
            var out: [String: [String: Any]] = [:]
            for family in root["families"] as? [[String: Any]] ?? [] {
                for v in family["variants"] as? [[String: Any]] ?? [] { out[v["id"] as? String ?? ""] = v }
            }
            return out
        }
        func flatten(_ value: Any, _ path: String, into out: inout [String: String]) {
            if let map = value as? [String: Any] {
                for (k, v) in map { flatten(v, path.isEmpty ? k : "\(path).\(k)", into: &out) }
            } else if let list = value as? [Any] {
                for (i, v) in list.enumerated() { flatten(v, "\(path)[\(i)]", into: &out) }
            } else {
                out[path] = "\(value)".lowercased()
            }
        }
        let d = variants(desktop), p = variants(ios)
        var drift: [String] = []
        for id in ["codegraff-light", "codegraff-dark"] {
            var want: [String: String] = [:], got: [String: String] = [:]
            flatten(try XCTUnwrap(d[id], id), "", into: &want)
            flatten(try XCTUnwrap(p[id], id), "", into: &got)
            for key in Set(want.keys).union(got.keys).sorted()
            where !key.hasPrefix("source") && key != "recommendedSurfaceTreatment" && want[key] != got[key] {
                drift.append("\(id) \(key): desktop \(want[key] ?? "none"), phone \(got[key] ?? "none")")
            }
        }
        XCTAssertEqual(drift, [], drift.joined(separator: "\n"))
    }
}
