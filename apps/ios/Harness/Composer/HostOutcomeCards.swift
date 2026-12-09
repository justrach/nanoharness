// The cards that say what the host did (docs/test-plans/ios-host-outcomes.md):
// the answer card the question panel shows once this phone sent an answer or
// Cancel question, and an agent's MCP server proposal, which the phone shows
// but never answers. The words come from the rules in Models/HostOutcomes.swift.

import SwiftUI

/// What the host did with this phone's answer: waiting, answered, given back, or closed.
struct QuestionOutcomeCard: View {
    @AppStorage(DuoChat.foldableKey) private var duoChat = false
    let outcome: QuestionOutcome
    /// What was sent, "Catalog source: Local device", when the phone knows it.
    var sent: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(outcome.phase == .done ? Theme.accent : Theme.textMuted)
                    .accessibilityHidden(true)
                Text(outcome.title)
                    .font(Theme.sans(13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if !outcome.detail.isEmpty {
                Text(outcome.detail)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let sent, !sent.isEmpty {
                Text(sent)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SolidOrGlass(solid: duoChat, shape: RoundedRectangle(cornerRadius: 22)))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(hairline(0.05), lineWidth: 1))
        .padding(.horizontal, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(outcome.accessibilityLabel)
        .accessibilityValue(sent ?? "")
        .accessibilityIdentifier("question-outcome")
        .transition(.opacity)
    }

    private var symbol: String {
        switch outcome.phase {
        case .waiting: return "clock"
        case .done: return "checkmark.circle.fill"
        case .reopen: return "arrow.uturn.backward.circle"
        case .closed: return "xmark.circle"
        }
    }
}

/// An agent's MCP server proposal, read-only: what it would add, that only the
/// host can answer it, and the host's outcome once decided. No controls.
struct McpProposalCard: View {
    @AppStorage(DuoChat.foldableKey) private var duoChat = false
    let state: McpProposalCardState
    var title = McpProposalPhone.header
    /// Drawn in the transcript rather than over the composer.
    var inTranscript = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "server.rack")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textMuted)
                    .accessibilityHidden(true)
                Text(title)
                    .font(Theme.sans(13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if let servers = state.summary?.servers, !servers.isEmpty {
                Text(servers.joined(separator: ", "))
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let reason = state.summary?.reason {
                Text("In the agent's words: \(reason)")
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(state.outcome == .added ? Theme.accent : Theme.textMuted)
                    .accessibilityHidden(true)
                Text(state.status)
                    .font(Theme.sans(12, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !state.hostOnly.isEmpty {
                Text(state.hostOnly)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardSurface(inTranscript: inTranscript, solid: duoChat))
        .padding(.horizontal, inTranscript ? 0 : 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.accessibilityLabel)
        .accessibilityValue(state.summary?.reason.map { "In the agent's words: \($0)" } ?? "")
        .accessibilityIdentifier("mcp-proposal-card")
        .transition(.opacity)
    }

    private var symbol: String {
        switch state.outcome {
        case .waiting: return "clock"
        case .added: return "checkmark.circle.fill"
        case .unknown: return "questionmark.circle"
        case .declined, .timedOut, .withdrawn, .failed: return "xmark.circle"
        }
    }

    /// Over the composer: the panel's surface. In the transcript: one quiet bordered container.
    private struct CardSurface: ViewModifier {
        let inTranscript: Bool
        let solid: Bool

        func body(content: Content) -> some View {
            if inTranscript {
                content.overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1))
            } else {
                content
                    .modifier(SolidOrGlass(solid: solid, shape: RoundedRectangle(cornerRadius: 22)))
                    .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(hairline(0.05), lineWidth: 1))
            }
        }
    }
}
