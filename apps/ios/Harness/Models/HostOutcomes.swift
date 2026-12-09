// What the phone says about things only the host decides: what happened to an
// answer it sent, an agent's MCP server proposal, and a tool call's outcome.
// The rules are pure functions so the shared vectors can call them:
// apps/parity/vectors/question-outcomes.json, apps/parity/vectors/mcp-proposal-phone.json
// and protocol/desktop/rules.json (toolOutcome, toolStatusWords). The plan is
// docs/test-plans/ios-host-outcomes.md.
//
// STUBS: every function below returns what the phone does today (or nothing),
// so the tests fail for the missing behaviour. Replace the bodies; keep the
// signatures unless a test is changed with them.

import Foundation
import Loro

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
        title  // STUB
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
    /// The answer and dismissal commands in the ledger, in ledger order. Runs,
    /// steers, interrupts and rows without an id or request id are skipped.
    static func commands(in ledger: [LoroValue]) -> [LedgerQuestionCommand] {
        []  // STUB
    }

    /// `deviceId`'s newest answer or dismissal for `requestId`.
    static func latest(for requestId: String, deviceId: String,
                       in commands: [LedgerQuestionCommand]) -> LedgerQuestionCommand? {
        nil  // STUB
    }

    /// The phone's card for its own sent command. `host` names the computer
    /// the chat runs on.
    static func outcome(for command: LedgerQuestionCommand, questionOpen: Bool,
                        host: String, now: Int64) -> QuestionOutcome {
        // STUB: today the phone says "Answered" the moment it sends.
        command.kind == .answer
            ? QuestionOutcome(phase: .done, title: "Answered", detail: "")
            : QuestionOutcome(phase: .done, title: "Question dismissed", detail: "")
    }

    /// The card a chat shows for `requestId` after this device answered it,
    /// from the transcript and the ledger; nil when this device sent nothing.
    static func card(requestId: String, entries: [MessageEntry], ledger: [LoroValue],
                     deviceId: String, host: String, now: Int64) -> QuestionOutcome? {
        nil  // STUB
    }

    /// What a transcript's question chip says.
    static func chipStatus(requestId: String, resolved: Bool, commands: [LedgerQuestionCommand],
                           deviceId: String, deviceName: (String) -> String?) -> String {
        resolved ? "Answered" : "Awaiting your answer…"  // STUB
    }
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

    /// The proposal a question carries, when `mcpProposal` is an object.
    static func proposal(in question: UserInputQuestion) -> McpProposalSummary? {
        nil  // STUB
    }

    /// Whether this phone may answer the request. Never an MCP server proposal.
    static func phoneCanAnswer(requestId: String, questions: [UserInputQuestion]) -> Bool {
        true  // STUB
    }

    /// Whether a tool call is the agent's `propose_mcp_server`.
    static func isProposeCall(_ call: RenderToolCall) -> Bool {
        false  // STUB
    }

    /// The propose tool's result for the question `requestId`, from its entry.
    static func result(for requestId: String, in entries: [MessageEntry]) -> (output: String?, isError: Bool)? {
        nil  // STUB
    }

    /// The host's outcome, from the propose tool's result once the question closed.
    static func outcome(questionOpen: Bool, toolOutput: String?, toolIsError: Bool) -> McpProposalOutcome {
        .waiting  // STUB
    }

    /// The card's status line for `outcome`.
    static func status(_ outcome: McpProposalOutcome, host: String) -> String {
        ""  // STUB
    }

    /// Why the phone can't answer, naming the host.
    static func hostOnly(host: String) -> String {
        ""  // STUB
    }

    /// The read-only card for `requestId`, or nil when it isn't a proposal.
    static func card(for requestId: String, in entries: [MessageEntry], host: String) -> McpProposalCardState? {
        nil  // STUB
    }
}

// MARK: - Tool call outcomes (protocol/desktop/rules.json `toolOutcome`)

enum ToolOutcomeKind: String, Equatable, Sendable, CaseIterable {
    case ok, blocked, noMatch, failed

    /// The outcome of a decoded tool part.
    static func of(_ part: MessagePart) -> ToolOutcomeKind {
        // STUB: today every error is a failure.
        if case .tool(_, _, let isError, _) = part, isError { return .failed }
        return .ok
    }

    /// The row's status word (`toolStatusWords`).
    var statusWord: String {
        self == .ok ? "" : "Failed"  // STUB
    }

    /// Whether the row's status is drawn in the danger role (`toolStatusTones`).
    var isDanger: Bool {
        self != .ok  // STUB
    }

    /// A running call's status word.
    static let runningWord = "Running"
}
