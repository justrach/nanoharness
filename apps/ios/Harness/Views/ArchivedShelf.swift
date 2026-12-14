// Archived shelf — the desktop sidebar's settled shelf for archived sessions
// (shell/spaces.rs `render_archived_section`), sitting under the active list:
// a hairline header that folds ("Archived" open / "Archived (N)" collapsed,
// open by default, session-transient), slim rows, and Show-more paging
// (10, then +25). The desktop's hover-swapped Unarchive pill becomes
// swipe-to-unarchive here, mirroring the active rows' swipe-to-archive.

import SwiftUI

private extension Chat {
    var shelfRowId: String { "archived-\(id)" }
}

struct ArchivedSection: View {
    @Environment(AppModel.self) private var model
    /// Scope, matching the list above it: nil = All.
    var spaceId: String?
    /// Home's search text; archived sessions are searchable too.
    var query: String = ""
    @Binding var path: [Route]

    // spaces.rs INITIAL/PAGE. Both session-transient, like the desktop's.
    @State private var open = true
    @State private var shown = ArchivedSection.initialCount
    private static let initialCount = 10
    private static let pageSize = 25

    private static let rowInsets = EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14)  // + 10 = the 24pt gutter

    var body: some View {
        let archived = model.archivedMatches(in: spaceId, query: query)
        if !archived.isEmpty {
            Section {
                header(count: archived.count)
                if open {
                    // Distinct identity namespace (desktop's "archived-{id}"
                    // vs "c:{id}" FLIP keys): the SAME id in both ForEach made
                    // SwiftUI animate archiving as a cross-section MOVE — the
                    // full-size row flew down through its neighbors and landed
                    // in the shelf before snapping to the slim style. With
                    // separate ids it's a clean exit + entrance.
                    ForEach(archived.prefix(shown), id: \.shelfRowId) { chat in
                        row(chat)
                    }
                    if archived.count > shown {
                        showMore(remaining: archived.count - shown)
                    }
                }
            }
        }
    }

    private func header(count: Int) -> some View {
        Button {
            withAnimation(Motion.collapse) {
                open.toggle()
                shown = Self.initialCount
            }
        } label: {
            HStack(spacing: 8) {
                Text(open ? "Archived" : "Archived (\(count))")
                    .font(Theme.sans(Theme.previewSize, weight: .semibold))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize()
                Rectangle()
                    .fill(Theme.border.opacity(0.6))
                    .frame(height: 1)
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.textMuted)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: Theme.hitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(open ? "Collapse archived" : "Expand archived, \(count) sessions")
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(Self.rowInsets)
    }

    /// The smaller marks and names share the columns of the active list.
    private func row(_ chat: Chat) -> some View {
        Button {
            path.append(.chat(chat.id))
        } label: {
            HStack(spacing: Theme.spaceMD) {
                Color.clear.frame(width: Theme.rowAvatar, height: Theme.spaceLG)
                    .overlay {
                        if let harness = chat.config?.harness {
                            HarnessBadge(harness: harness, size: Theme.spaceLG, dimmed: true)
                        }
                    }
                Text(chat.displayTitle)
                    .font(Theme.sans(Theme.previewSize))
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(relativeTime(chat.lastMessageAt ?? chat.createdAt))
                    .font(Theme.numeric(Theme.metaSize))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(minHeight: Theme.hitTarget)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(PressWashButtonStyle())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(Self.rowInsets)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            // The unarchived row moves up into the active list. A resort
            // animation left a second copy of the title beside it; the
            // destructive role left the shelf drawn under it, so neither
            // (#453, SwipeRemoval).
            Button(role: SwipeRemoval.role(for: .movesUp)) {
                SwipeRemoval.perform {
                    model.unarchive(chatId: chat.id)
                }
            } label: {
                Label("Unarchive", systemImage: "arrow.up.bin")
            }
            .tint(Theme.surfaceRaised)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            hideButton(chat, swipe: true)
        }
        .contextMenu {
            Button("Unarchive", systemImage: "arrow.up.bin") {
                withAnimation(Motion.resort) { model.unarchive(chatId: chat.id) }
            }
            if !model.hiddenArchivedIds.contains(chat.id) {
                hideButton(chat)
            }
        }
    }

    /// Hide from this shelf (desktop Chat history's Hide): the session stays
    /// archived on every device, and search still finds it. From a swipe the
    /// change leaves the row's exit to the swipe (#453, SwipeRemoval); during
    /// a search the hidden row stays listed, so it takes no destructive role.
    private func hideButton(_ chat: Chat, swipe: Bool = false) -> some View {
        Button(role: swipe ? SwipeRemoval.role(for: hideRemovesRow(chat) ? .leaves : .mayStay) : nil) {
            if swipe {
                SwipeRemoval.perform { model.hideArchived(chatId: chat.id) }
            } else {
                withAnimation(Motion.resort) { model.hideArchived(chatId: chat.id) }
            }
        } label: {
            Label("Hide", systemImage: "eye.slash")
        }
        .tint(Theme.textMuted)
        .accessibilityIdentifier("archived-hide")
    }

    /// Whether hiding `chat` takes it off the shelf as it is filtered now.
    private func hideRemovesRow(_ chat: Chat) -> Bool {
        Self.hideRemovesRow(chat, hidden: model.hiddenArchivedIds, query: query,
                            names: model.homeFilterNames)
    }

    /// The shelf's own filter decides: hiding removes the row unless a
    /// search, which still surfaces hidden sessions, keeps it listed.
    static func hideRemovesRow(_ chat: Chat, hidden: Set<String>, query: String,
                               names: (Chat) -> HomeFilter.Names) -> Bool {
        let before = HomeFilter.archivedShelf([chat], hidden: hidden, query: query, names: names)
        let after = HomeFilter.archivedShelf([chat], hidden: hidden.union([chat.id]), query: query, names: names)
        return !before.isEmpty && after.isEmpty
    }

    private func showMore(remaining: Int) -> some View {
        Button {
            shown = max(shown, Self.initialCount) + Self.pageSize
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textMuted.opacity(0.55))
                Text("Show \(min(remaining, Self.pageSize)) more")
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.textMuted.opacity(0.55))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(PressWashButtonStyle())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(Self.rowInsets)
    }
}
