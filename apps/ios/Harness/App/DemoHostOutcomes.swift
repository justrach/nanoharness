// Demo rigs for the host-outcome UI tests (HarnessUITests/HostOutcomesUITests.swift,
// docs/test-plans/ios-host-outcomes.md). Synthetic data only. Each rig changes
// the demo's "chat-picker" chat, whose computer is the demo's "MacBook Pro":
//
//   -demo-question-ledger <status>   its open question, with this phone's answer
//                                    already in the command ledger at <status>
//                                    (pending, applied, rejected, expired, ...)
//   -demo-mcp-proposal <state>       its question replaced by an agent's MCP
//                                    server proposal: open, declined or added
//   -demo-tool-outcomes              a turn whose three commands were blocked,
//                                    matched nothing and failed (rules.json
//                                    toolGroupSummary's last case)
//
// These only seed the transcript and the ledger, through the same decoding a
// synced doc goes through; what the phone shows for them is the app's.

import Foundation
import Loro

@MainActor
enum DemoHostOutcomes {
    static let chatId = "chat-picker"
    static let proposalRequestId = "mcp-proposal-demo"

    static func seed(_ store: SessionStore, chatId: String,
                     arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard chatId == Self.chatId else { return }
        if let state = value(after: "-demo-mcp-proposal", in: arguments) {
            store.setEntries(proposalTurn(state: state))
        }
        if let status = value(after: "-demo-question-ledger", in: arguments) {
            seedLedger(store, status: status)
        }
        if arguments.contains("-demo-tool-outcomes") {
            store.setEntries(store.entries + [toolOutcomesTurn()])
        }
    }

    /// One turn of three commands, as the doc holds them with their output.
    private static func toolOutcomesTurn() -> MessageEntry {
        let calls: [[String: Any]] = [
            ["kind": "tool", "id": "blocked", "isError": true,
             "call": ["kind": "exec", "command": "sed -n '1,1p' sample.txt"],
             "output": "orchestrator Phase 1 planning is read-only \u{2014} only read-only commands run now. Include this command in exit_plan_mode(plan) for Phase 2."],
            ["kind": "tool", "id": "no-match", "isError": true,
             "call": ["kind": "exec", "command": "grep -nF -- beta sample.txt"], "output": "[exit code 1]"],
            ["kind": "tool", "id": "failed", "isError": true,
             "call": ["kind": "exec", "command": "cat missing.txt"],
             "output": "cat: missing.txt: No such file or directory\n[exit code 1]"],
        ]
        let parts = [MessagePart.text(id: "t0", text: "Checking the sample files.")]
            + calls.compactMap { SessionStore.partFrom(.fromJSON($0)) }
        // Still streaming with the calls last, so the group opens on its own and its rows show.
        return MessageEntry(id: "tool-outcomes-turn", role: .assistant, parts: parts,
                            createdAt: nowMs(), deviceId: "dev-mac", status: .streaming)
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let ix = arguments.firstIndex(of: flag), ix + 1 < arguments.count else { return nil }
        return arguments[ix + 1]
    }

    /// This phone's answer to the demo question ("req-1"), at `status`.
    private static func seedLedger(_ store: SessionStore, status: String) {
        let issuedAt = nowMs()
        var row: [String: Any] = [
            "id": "demo-answer",
            "kind": "respondInput",
            "payload": ["kind": "respondInput", "requestId": "req-1",
                        "answers": [["questionId": "q1", "labels": ["Local device"]]]],
            "issuedBy": store.deviceId,
            "issuedAt": issuedAt,
            "expiresAt": issuedAt + 3_600_000,
            "status": status,
        ]
        if status == "rejected" { row["resolution"] = "synthetic checkout could not be created" }
        guard case .map(let fields) = LoroValue.fromJSON(row) else { return }
        do {
            let map = try store.doc.getList(id: "commands").pushContainer(child: LoroMap())
            for (key, value) in fields { try map.insert(key: key, v: value) }
            store.doc.commit()
        } catch {}
    }

    private static func proposalTurn(state: String) -> [MessageEntry] {
        let decided = state != "open"
        let words: [String: String] = [
            "declined": "The person chose not to add it, so nothing was added. Don't propose it again unless they ask for it.",
            "added": "The person added notes-mcp. It is saved in /demo/fieldnotes/.mcp.json, for this project. notes-mcp: Connected. Its tools reach you once it connects, from your next step.",
        ]
        var tool: [String: Any] = ["kind": "tool", "id": "propose",
                                   "call": ["kind": "unknown", "name": "mcp__harness__propose_mcp_server"]]
        if decided, let output = words[state] {
            tool["output"] = output
            tool["isError"] = false
        }
        let input: [String: Any] = [
            "kind": "input", "id": proposalRequestId, "resolved": decided,
            "questions": [[
                "id": "mcp-proposal", "header": "Add an MCP server?",
                "question": "**notes-mcp** · a command on this computer\n\n`npx -y @acme/notes-mcp`",
                "options": ["Add", "Don't add"], "multiSelect": false, "requiresHumanUi": true,
                "mcpProposal": [
                    "scope": "project", "savedTo": "/demo/fieldnotes/.mcp.json",
                    "servers": [["name": "notes-mcp", "transport": "stdio", "command": "npx",
                                 "args": ["-y", "@acme/notes-mcp"]]],
                    "notes": ["runs_command"],
                    "reason": "To keep the demo field notes in one place.",
                ],
            ]],
        ]
        let parts = [tool, input].compactMap { SessionStore.partFrom(.fromJSON($0)) }
        let now = nowMs()
        return [
            MessageEntry(id: "proposal-ask", role: .user,
                         parts: [.text(id: "t0", text: "Keep my field notes somewhere the agent can read them.")],
                         createdAt: now - 60_000, deviceId: "ios-demo", status: .complete),
            MessageEntry(id: "proposal-turn", role: .assistant,
                         parts: [.text(id: "t0", text: "A notes server would let me read them directly.")] + parts,
                         createdAt: now - 50_000, deviceId: "dev-mac", status: decided ? .complete : .streaming),
        ]
    }
}
