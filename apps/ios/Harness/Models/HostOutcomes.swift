// What the phone says about things only the host decides: what happened to an
// answer it sent, an agent's MCP server proposal, and a tool call's outcome.
// The rules are pure functions so the shared vectors can call them:
// apps/parity/vectors/question-outcomes.json, apps/parity/vectors/mcp-proposal-phone.json
// and protocol/desktop/rules.json (toolOutcome, toolStatusWords). The plan is
// docs/test-plans/ios-host-outcomes.md.

import Foundation
import Loro

// MARK: - The host's name in a sentence

/// The computer a chat runs on, as the cards name it: its name trimmed, or
/// "your computer" when the phone doesn't know it.
private struct HostName {
    /// For the middle of a sentence ("on MacBook Pro", "on your computer").
    let inline: String
    /// For the start of a sentence ("MacBook Pro took…", "Your computer took…").
    let leading: String

    init(_ raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            inline = "your computer"
            leading = "Your computer"
        } else {
            inline = name
            leading = name
        }
    }
}

/// `text` ending in a full stop, unless it already ends in one or another closing mark.
private func sentence(_ text: String) -> String {
    guard let last = text.last else { return text }
    return ".?!".contains(last) ? text : text + "."
}

// MARK: - Question outcomes

/// An answer or a Cancel question this device sent (the ledger's `kind`).
enum QuestionCommandKind: String, Equatable, Sendable {
    case answer = "respondInput"
    case dismiss = "dismissInput"
}

/// What the phone does with a sent answer, from the host's status.
enum QuestionOutcomePhase: String, Equatable, Sendable {
    /// The host hasn't confirmed it: pending, no status yet, or a status this
    /// app doesn't know. Never drawn as success.
    case waiting
    /// The host applied it.
    case done
    /// The host didn't take it and the question is still open: the answer is
    /// given back to send again.
    case reopen
    /// The host didn't take it and the question has closed.
    case closed
}

struct QuestionOutcome: Equatable, Sendable {
    var phase: QuestionOutcomePhase
    var title: String
    var detail: String

    /// What VoiceOver reads for the card: the title, then the detail.
    var accessibilityLabel: String {
        detail.isEmpty ? title : "\(sentence(title)) \(detail)"
    }
}

/// One answer or dismissal in the chat doc's command ledger (`commands`).
struct LedgerQuestionCommand: Equatable, Sendable {
    var id: String
    var kind: QuestionCommandKind
    var requestId: String
    var issuedBy: String
    var issuedAt: Int64
    var expiresAt: Int64?
    /// The host's status as written; nil when the row has none.
    var status: String?
    var resolution: String?
    /// The labels an answer carried, in order (empty for a dismissal).
    var labels: [String]
}

enum QuestionOutcomes {
    /// The statuses the host writes (`crates/doc` `set_command_status`), exactly
    /// as written. Anything else is a status this app doesn't know.
    private enum HostStatus: String {
        case pending, applied, rejected, expired, superseded, cancelled
    }

    /// The answer and dismissal commands in the ledger, in ledger order. Runs,
    /// steers, interrupts and rows without an id or request id are skipped.
    static func commands(in ledger: [LoroValue]) -> [LedgerQuestionCommand] {
        ledger.compactMap { value in
            guard let row = value.mapValue, let id = row["id"]?.stringValue else { return nil }
            let payload = row["payload"]?.mapValue ?? [:]
            // Older rows carry the kind only in the payload.
            guard let rawKind = row["kind"]?.stringValue ?? payload["kind"]?.stringValue,
                  let kind = QuestionCommandKind(rawValue: rawKind),
                  let requestId = payload["requestId"]?.stringValue else { return nil }
            var labels: [String] = []
            if kind == .answer {
                for answer in payload["answers"]?.listValue ?? [] {
                    labels += (answer.mapValue?["labels"]?.listValue ?? []).compactMap(\.stringValue)
                }
            }
            return LedgerQuestionCommand(id: id, kind: kind, requestId: requestId,
                                         issuedBy: row["issuedBy"]?.stringValue ?? "",
                                         issuedAt: row["issuedAt"]?.i64Value ?? 0,
                                         expiresAt: row["expiresAt"]?.i64Value,
                                         status: row["status"]?.stringValue,
                                         resolution: row["resolution"]?.stringValue,
                                         labels: labels)
        }
    }

    /// `deviceId`'s newest answer or dismissal for `requestId`.
    static func latest(for requestId: String, deviceId: String,
                       in commands: [LedgerQuestionCommand]) -> LedgerQuestionCommand? {
        newest(commands.filter { $0.requestId == requestId && $0.issuedBy == deviceId })
    }

    /// The newest by `issuedAt`; on a tie, the later in ledger order.
    private static func newest(_ commands: [LedgerQuestionCommand]) -> LedgerQuestionCommand? {
        commands.reduce(nil) { best, next in
            guard let best else { return next }
            return next.issuedAt >= best.issuedAt ? next : best
        }
    }

    /// The phone's card for its own sent command. `host` names the computer
    /// the chat runs on.
    static func outcome(for command: LedgerQuestionCommand, questionOpen: Bool,
                        host: String, now: Int64) -> QuestionOutcome {
        let host = HostName(host)
        let answer = command.kind == .answer
        let status: HostStatus?
        switch command.status {
        // No status yet reads as pending, as `SessionStore.undeliverable` does for sends.
        case nil: status = .pending
        case let raw?: status = HostStatus(rawValue: raw)
        }
        guard var status else {
            // A status from a newer host this app doesn't know: never done.
            return waiting(answer: answer, host: host)
        }
        // The host will never run a command past its expiry.
        if status == .pending, let expiresAt = command.expiresAt, expiresAt <= now { status = .expired }
        switch status {
        case .pending:
            return waiting(answer: answer, host: host)
        case .applied:
            return answer
                ? QuestionOutcome(phase: .done, title: "Answered", detail: "\(host.leading) took your answer.")
                : QuestionOutcome(phase: .done, title: "Question cancelled", detail: "\(host.leading) cancelled the question.")
        case .rejected, .expired, .superseded, .cancelled:
            guard questionOpen else {
                let what = answer ? "your answer" : "Cancel question"
                return QuestionOutcome(phase: .closed, title: "Question closed",
                                       detail: "The question closed on \(host.inline) before \(what) was used.")
            }
            return answer ? givenBack(status, reason: command.resolution, host: host)
                          : notCancelled(status, reason: command.resolution, host: host)
        }
    }

    private static func waiting(answer: Bool, host: HostName) -> QuestionOutcome {
        QuestionOutcome(phase: .waiting, title: "Waiting for \(host.inline)",
                        detail: "\(host.leading) hasn't confirmed \(answer ? "your answer" : "Cancel question") yet.")
    }

    /// The host's reason, trimmed of spaces and a closing full stop; nil when nothing is left.
    private static func reason(_ raw: String?) -> String? {
        var text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix(".") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func givenBack(_ status: HostStatus, reason raw: String?, host: HostName) -> QuestionOutcome {
        let again = "It's still here to send again."
        switch status {
        case .expired:
            return QuestionOutcome(phase: .reopen, title: "Expired",
                                   detail: "Your answer expired before \(host.inline) took it. \(again)")
        case .superseded:
            return QuestionOutcome(phase: .reopen, title: "Another answer came first",
                                   detail: "Another answer reached \(host.inline) first. Yours is still here to send again.")
        case .cancelled:
            return QuestionOutcome(phase: .reopen, title: "Withdrawn",
                                   detail: "Your answer was withdrawn before \(host.inline) took it. \(again)")
        default:
            let why = reason(raw).map { ": \($0)" } ?? ""
            return QuestionOutcome(phase: .reopen, title: "Not taken",
                                   detail: "\(host.leading) didn't take your answer\(why). \(again)")
        }
    }

    private static func notCancelled(_ status: HostStatus, reason raw: String?, host: HostName) -> QuestionOutcome {
        let open = "The question is still open."
        let detail: String
        switch status {
        case .expired: detail = "Cancel question expired before \(host.inline) took it. \(open)"
        case .superseded: detail = "Another reply reached \(host.inline) first. \(open)"
        case .cancelled: detail = "Cancel question was withdrawn before \(host.inline) took it. \(open)"
        default:
            let why = reason(raw).map { ": \($0)" } ?? ""
            detail = "\(host.leading) didn't cancel the question\(why). \(open)"
        }
        return QuestionOutcome(phase: .reopen, title: "Not cancelled", detail: detail)
    }

    /// The card a chat shows for `requestId` after this device answered it,
    /// from the transcript and the ledger; nil when this device sent nothing.
    static func card(requestId: String, entries: [MessageEntry], ledger: [LoroValue],
                     deviceId: String, host: String, now: Int64) -> QuestionOutcome? {
        guard let question = inputPart(requestId, in: entries) else { return nil }
        return card(requestId: requestId, questions: question.questions, questionOpen: !question.resolved,
                    commands: commands(in: ledger), deviceId: deviceId, host: host, now: now)
    }

    /// The same card from the ledger as the store already read it. A proposal
    /// never gets one: its read-only card shows instead.
    static func card(requestId: String, questions: [UserInputQuestion], questionOpen: Bool,
                     commands: [LedgerQuestionCommand], deviceId: String,
                     host: String, now: Int64) -> QuestionOutcome? {
        guard McpProposalPhone.phoneCanAnswer(requestId: requestId, questions: questions),
              let command = latest(for: requestId, deviceId: deviceId, in: commands) else { return nil }
        return outcome(for: command, questionOpen: questionOpen, host: host, now: now)
    }

    /// The input part asking `requestId`, newest first.
    static func inputPart(_ requestId: String, in entries: [MessageEntry])
        -> (questions: [UserInputQuestion], resolved: Bool)? {
        for entry in entries.reversed() {
            for part in entry.parts.reversed() {
                if case .input(_, let id, let questions, let resolved) = part, id == requestId {
                    return (questions, resolved)
                }
            }
        }
        return nil
    }

    /// What a transcript's question chip says.
    static func chipStatus(requestId: String, resolved: Bool, commands: [LedgerQuestionCommand],
                           deviceId: String, deviceName: (String) -> String?) -> String {
        guard resolved else { return "Awaiting your answer…" }
        // Who answered: the newest applied answer or dismissal for this request.
        guard let applied = newest(commands.filter { $0.requestId == requestId && $0.status == "applied" }) else {
            return "Closed"
        }
        if applied.kind == .dismiss { return "Cancelled" }
        if applied.issuedBy == deviceId { return "Answered" }
        if let name = deviceName(applied.issuedBy)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "Answered on \(name)"
        }
        return "Answered on another device"
    }

    /// The card the question panel shows: the host's word on this device's
    /// newest command in the ledger, or waiting while a send from this panel
    /// isn't in the ledger yet. That wait ends when the command would have
    /// expired, so a send that never reached the ledger is given back rather
    /// than waiting while the panel lives. Nil when nothing was sent for `requestId`.
    static func shown(requestId: String, sentHere: QuestionPanelSend?, sent: LedgerQuestionCommand?,
                      host: String, now: Int64) -> QuestionOutcome? {
        if let sentHere, sentHere.requestId == requestId, (sent?.issuedAt ?? .min) < sentHere.at {
            let pending = LedgerQuestionCommand(id: "", kind: sentHere.kind, requestId: requestId, issuedBy: "",
                                                issuedAt: sentHere.at, expiresAt: sentHere.at + commandDefaultTtlMs,
                                                status: "pending", resolution: nil, labels: [])
            return outcome(for: pending, questionOpen: true, host: host, now: now)
        }
        guard let sent else { return nil }
        return outcome(for: sent, questionOpen: true, host: host, now: now)
    }

    /// What a given-back answer puts back in the panel: its options picked
    /// when each label is one, otherwise the labels as typed text. Nil when
    /// there is nothing to put back.
    static func refill(_ sent: LedgerQuestionCommand?, into question: UserInputQuestion) -> QuestionRefill? {
        guard let sent, sent.kind == .answer, !sent.labels.isEmpty else { return nil }
        if sent.labels.allSatisfy(question.options.contains) { return .picked(Set(sent.labels)) }
        return .typed(sent.labels.joined(separator: ", "))
    }
}

/// What the question panel sent and when, until the ledger shows it.
struct QuestionPanelSend: Equatable, Sendable {
    var requestId: String
    var kind: QuestionCommandKind
    var at: Int64
}

/// A given-back answer, ready to send again.
enum QuestionRefill: Equatable, Sendable {
    case picked(Set<String>)
    case typed(String)
}

// MARK: - MCP server proposals

/// What an agent's MCP server proposal names, from the question's `mcpProposal`.
struct McpProposalSummary: Equatable, Sendable {
    var servers: [String]
    var scope: String?
    var savedTo: String?
    var reason: String?
}

enum McpProposalOutcome: String, Equatable, Sendable {
    case waiting, added, declined, timedOut, withdrawn, failed, unknown
}

struct McpProposalCardState: Equatable, Sendable {
    var summary: McpProposalSummary?
    var outcome: McpProposalOutcome
    /// "Waiting for an answer on MacBook Pro", "Added on MacBook Pro", ...
    var status: String
    /// Why only the host can answer, naming it.
    var hostOnly: String
    var accessibilityLabel: String
}

enum McpProposalPhone {
    /// `harness_proto::mcp_propose::REQUEST_PREFIX`: the engine routes an
    /// answer to the proposal handler by this prefix.
    static let requestPrefix = "mcp-proposal-"

    /// The proposal question's header (`protocol/desktop/mcp-propose.json` `header`).
    static let header = "Add an MCP server?"

    /// The propose tool's name (`mcp-propose.json` `tool`).
    static let toolName = "propose_mcp_server"

    /// How each of the engine's replies starts (`mcp-propose.json` `replies`,
    /// `withdrawnWords`), so the outcome is read from the start of the result.
    private static let replyStarts: [(String, McpProposalOutcome)] = [
        ("The person said yes, but it wasn't saved", .failed),
        ("The person chose not to add it", .declined),
        ("The person didn't answer", .timedOut),
        ("The turn was stopped before the person answered", .withdrawn),
        ("Your turn ended before the person answered", .withdrawn),
    ]
    private static let addedStart = "The person added "

    /// The proposal a question carries, when `mcpProposal` is an object.
    static func proposal(in question: UserInputQuestion) -> McpProposalSummary? {
        guard case .object(let card)? = question.mcpProposal else { return nil }
        func text(_ key: String) -> String? {
            guard case .string(let value)? = card[key] else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var servers: [String] = []
        if case .array(let list)? = card["servers"] {
            for server in list {
                if case .object(let fields) = server, case .string(let name)? = fields["name"], !name.isEmpty {
                    servers.append(name)
                }
            }
        }
        return McpProposalSummary(servers: servers, scope: text("scope"), savedTo: text("savedTo"),
                                  reason: text("reason"))
    }

    /// Whether this phone may answer the request. Never an MCP server proposal:
    /// not one whose id has the engine's prefix (matched as the engine matches
    /// it), and not a question carrying a proposal card under another id.
    static func phoneCanAnswer(requestId: String, questions: [UserInputQuestion]) -> Bool {
        !requestId.hasPrefix(requestPrefix) && !questions.contains { proposal(in: $0) != nil }
    }

    /// Whether a tool call is the agent's `propose_mcp_server`.
    static func isProposeCall(_ call: RenderToolCall) -> Bool {
        switch call.tag {
        case "mcp":
            return call.string("tool") == toolName
        case "unknown":
            guard let name = call.string("name") else { return false }
            if name == toolName { return true }
            // `mcp__<server>__<tool>`, as `harness_proto::agent::split_mcp_tool_name` reads it.
            let rest = name.dropFirst(5)
            guard name.hasPrefix("mcp__"), let split = rest.range(of: "__") else { return false }
            let server = rest[rest.startIndex..<split.lowerBound]
            let tool = rest[split.upperBound...]
            return !server.isEmpty && tool == toolName
        default:
            return false
        }
    }

    /// The propose tool's result for the question `requestId`, from its entry:
    /// the propose call in the same entry nearest the question, before or after
    /// it. Nil when the entry holds no propose call; the output is nil until
    /// the call has a result.
    static func result(for requestId: String, in entries: [MessageEntry]) -> (output: String?, isError: Bool)? {
        for entry in entries.reversed() {
            guard let at = entry.parts.firstIndex(where: {
                if case .input(_, let id, _, _) = $0 { return id == requestId }
                return false
            }) else { continue }
            var best: (distance: Int, output: String?, isError: Bool)?
            for (ix, part) in entry.parts.enumerated() {
                guard case .tool(_, let call, let isError, let resolved) = part, isProposeCall(call) else { continue }
                let distance = abs(ix - at)
                if best == nil || distance < best!.distance {
                    best = (distance, resolved ? call.output : nil, isError)
                }
            }
            return best.map { ($0.output, $0.isError) }
        }
        return nil
    }

    /// The host's outcome, from the propose tool's result once the question closed.
    static func outcome(questionOpen: Bool, toolOutput: String?, toolIsError: Bool) -> McpProposalOutcome {
        guard !questionOpen else { return .waiting }
        guard let output = toolOutput?.trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty else {
            return .unknown
        }
        // Only a result the engine sent as success says it was added.
        if output.hasPrefix(addedStart) { return toolIsError ? .unknown : .added }
        return replyStarts.first { output.hasPrefix($0.0) }?.1 ?? .unknown
    }

    /// The card's status line for `outcome`.
    static func status(_ outcome: McpProposalOutcome, host: String) -> String {
        let host = HostName(host).inline
        switch outcome {
        case .waiting: return "Waiting for an answer on \(host)"
        case .added: return "Added on \(host)"
        case .declined: return "Not added: declined on \(host)"
        case .timedOut: return "Not added: no answer on \(host) in time"
        case .withdrawn: return "Not added: the turn ended before an answer"
        case .failed: return "Not added: \(host) couldn't save it"
        case .unknown: return "Closed on \(host). Check there whether it was added."
        }
    }

    /// Why the phone can't answer, naming the host.
    static func hostOnly(host: String) -> String {
        "Only \(HostName(host).inline) can add this server, because adding it runs a program on that computer. Answer it there."
    }

    /// The read-only card for `requestId`, or nil when it isn't a proposal.
    static func card(for requestId: String, in entries: [MessageEntry], host: String) -> McpProposalCardState? {
        guard let question = QuestionOutcomes.inputPart(requestId, in: entries),
              !phoneCanAnswer(requestId: requestId, questions: question.questions) else { return nil }
        let summary = question.questions.lazy.compactMap(proposal(in:)).first
        let open = !question.resolved
        let found = result(for: requestId, in: entries)
        let outcome = outcome(questionOpen: open, toolOutput: found?.output, toolIsError: found?.isError ?? false)
        let line = status(outcome, host: host)
        let only = outcome == .waiting ? hostOnly(host: host) : ""
        let header = question.questions.first?.header.trimmingCharacters(in: .whitespacesAndNewlines)
        var spoken = [sentence(header?.isEmpty == false ? header! : Self.header)]
        if let servers = summary?.servers, !servers.isEmpty { spoken.append(sentence(servers.joined(separator: ", "))) }
        spoken.append(sentence(line))
        if !only.isEmpty { spoken.append(only) }
        return McpProposalCardState(summary: summary, outcome: outcome, status: line, hostOnly: only,
                                    accessibilityLabel: spoken.joined(separator: " "))
    }
}

// MARK: - Tool call outcomes (protocol/desktop/rules.json `toolOutcome`)

enum ToolOutcomeKind: String, Equatable, Sendable, CaseIterable {
    case ok, blocked, noMatch, failed

    /// How graff's tool gate words a refusal, from the start of the output
    /// (`apps/nano/src/tool_outcome.zig` `blocked_prefixes`, `crates/proto` `TOOL_BLOCKED_PREFIXES`).
    static let blockedPrefixes = [
        "user declined this tool call",
        "tool denied (",
        "plan mode is on",
        "plan mode \u{2014} read-only access outside the project was declined",
        "orchestrator Phase 1 planning",
        "destructive git is blocked for subagents",
        "this subagent is read-only",
    ]

    /// Search programs whose exit status 1 means "no lines matched".
    private static let searchPrograms: Set<String> = ["grep", "egrep", "fgrep", "rg"]

    /// The outcome of a decoded tool part.
    static func of(_ part: MessagePart) -> ToolOutcomeKind {
        guard case .tool(_, let call, let isError, _) = part else { return .ok }
        return of(call, isError: isError)
    }

    /// The outcome of a call from its error bit and the output the phone kept.
    static func of(_ call: RenderToolCall, isError: Bool) -> ToolOutcomeKind {
        guard isError else { return .ok }
        let out = toolTrim(call.output ?? "")
        if blockedPrefixes.contains(where: { out.hasPrefix($0) }) { return .blocked }
        // graff ends a command's result with "[exit code N]"; with nothing
        // before it, the command printed nothing.
        if call.tag == "exec", !call.outputTruncated, out == "[exit code 1]",
           endsInSearch(singleLine(call.string("command") ?? "")) {
            return .noMatch
        }
        return .failed
    }

    /// Whether `command` is one pipeline whose last stage is a search program,
    /// so its exit status is that search's (`tool_outcome.zig` `endsInSearch`).
    static func endsInSearch(_ command: String) -> Bool {
        let bytes = Array(command.utf8)
        var quote: UInt8 = 0
        var stage = 0
        var i = 0
        while i < bytes.count {
            let ch = bytes[i]
            if quote != 0 {
                if ch == UInt8(ascii: "\\"), quote == UInt8(ascii: "\"") {
                    i += 1
                } else if ch == quote {
                    quote = 0
                }
                i += 1
                continue
            }
            switch ch {
            case UInt8(ascii: "\\"): i += 1
            case UInt8(ascii: "'"), UInt8(ascii: "\""): quote = ch
            case UInt8(ascii: ";"), UInt8(ascii: "&"), UInt8(ascii: "\n"), UInt8(ascii: "\r"): return false
            case UInt8(ascii: "|"):
                if i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "|") { return false }
                stage = i + 1
            default: break
            }
            i += 1
        }
        guard quote == 0, stage <= bytes.count else { return false }
        let last = String(decoding: bytes[stage...], as: UTF8.self)
        let words = last.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard let first = words.first else { return false }
        let program = first.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? String(first)
        if program == "git" { return words.count > 1 && words[1] == "grep" }
        return searchPrograms.contains(program)
    }

    /// The row's status word (`toolStatusWords`).
    var statusWord: String {
        switch self {
        case .ok: return ""
        case .blocked: return "Blocked"
        case .noMatch: return "No match"
        case .failed: return "Failed"
        }
    }

    /// Whether the row's status is drawn in the danger role (`toolStatusTones`).
    var isDanger: Bool {
        self == .failed
    }

    /// A running call's status word.
    static let runningWord = "Running"
}

/// Trim as the desktop's rule does: spaces, tabs and line breaks only.
func toolTrim(_ text: String) -> String {
    text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
}

/// One line for a chip (`harness_proto::view::single_line`): runs of
/// whitespace become one space, trimmed.
func singleLine(_ text: String) -> String {
    text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

extension ToolItem {
    /// How this call came out (`ToolOutcomeKind`).
    var outcome: ToolOutcomeKind { ToolOutcomeKind.of(call, isError: isError) }
}

extension RenderToolCall {
    /// The start of the tool's output, trimmed, as the decoder kept it: enough
    /// to read the outcome and the propose tool's result, never the whole of a
    /// long output.
    var output: String? { string(Self.outputKey) }
    /// Whether the kept output was cut short.
    var outputTruncated: Bool { fields[Self.outputTruncatedKey] as? Bool ?? false }

    static let outputKey = "part.output"
    static let outputTruncatedKey = "part.outputTruncated"
    /// How much of an output the decoder keeps, in Unicode scalars. Every
    /// refusal prefix and every propose reply fits well inside it.
    static let outputKeepScalars = 1024

    /// The fields a decoder adds for `output`: its start, trimmed as the
    /// desktop trims it. Reads only as far as it keeps, so a long output costs
    /// no more than a short one.
    static func keptOutput(_ output: String) -> [String: AnyHashable] {
        let space: Set<Unicode.Scalar> = [" ", "\t", "\r", "\n"]
        let scalars = output.unicodeScalars
        guard let start = scalars.firstIndex(where: { !space.contains($0) }) else { return [outputKey: ""] }
        if let cut = scalars.index(start, offsetBy: outputKeepScalars, limitedBy: scalars.endIndex),
           cut < scalars.endIndex, !scalars[cut...].allSatisfy(space.contains) {
            return [outputKey: String(scalars[start..<cut]), outputTruncatedKey: true]
        }
        return [outputKey: toolTrim(String(scalars[start...]))]
    }
}
