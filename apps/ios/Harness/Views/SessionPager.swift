// Session pager — swipe the open session's header (or the switcher pill) to
// move to the next or previous session you're juggling, without going back to
// Home. The page set is what's running or waiting on you, plus the open
// session; when nothing else is active it falls back to everything in the
// switcher so the swipe never dead-ends on a quiet day.
//
// The header and pill are the swipe surface on purpose: a full-screen swipe
// would fight the back gesture and horizontal scrolling in code and tables.

import SwiftUI

enum PageDirection {
    case previous, next
}

extension EnvironmentValues {
    /// Page the open session: set by the pager host, nil outside it.
    @Entry var pageSession: ((PageDirection) -> Void)? = nil
}

/// Which session a swipe lands on. Pure, so the rule is testable without UI.
enum SessionPaging {
    static func headerChats(showAuxiliary: Bool, load: () -> [Chat]) -> [Chat] {
        showAuxiliary ? load() : []
    }

    static func slideDuration(reduceMotion: Bool) -> Double { reduceMotion ? 0 : 0.18 }
    static func returnDuration(reduceMotion: Bool) -> Double { reduceMotion ? 0 : 0.12 }

    struct Entry: Equatable, Identifiable {
        let id: String
        let active: Bool
    }

    /// The counter, arrows and status marks must describe this same set.
    static func pageSet(of current: String, in entries: [Entry]) -> [Entry] {
        pageSet(of: current, in: entries, active: \.active)
    }

    static func pageSet<T: Identifiable>(of current: String, in entries: [T],
                                         active isActive: (T) -> Bool) -> [T] where T.ID == String {
        guard entries.contains(where: { $0.id == current }) else { return [] }
        let active = entries.filter { isActive($0) || $0.id == current }
        return active.count < 2 ? entries : active
    }

    /// `entries` are in switcher order (when you last called each session).
    /// Next is the older neighbour, previous the newer one.
    static func neighbors(of current: String, in entries: [Entry]) -> (previous: String?, next: String?) {
        let set = pageSet(of: current, in: entries)
        guard let index = set.firstIndex(where: { $0.id == current }) else { return (nil, nil) }
        return (index > 0 ? set[index - 1].id : nil,
                index + 1 < set.count ? set[index + 1].id : nil)
    }

    /// 1-based place of `current` in the page set and the set's size, for the
    /// "2 of 4" hint. Nil when there's nothing to page to.
    static func position(of current: String, in entries: [Entry]) -> (index: Int, count: Int)? {
        position(of: current, inPageSet: pageSet(of: current, in: entries))
    }

    static func position<T: Identifiable>(of current: String, inPageSet pages: [T]) -> (index: Int, count: Int)?
        where T.ID == String {
        guard pages.count > 1, let index = pages.firstIndex(where: { $0.id == current }) else { return nil }
        return (index + 1, pages.count)
    }

    @MainActor
    static func entries(model: AppModel, including current: String? = nil) -> [Entry] {
        // Home's switcher stays bounded, but header overflow must count every
        // eligible session and retain an older idle session while it is open.
        let juggled = JuggledSessions(model: model, limit: nil, including: current)
        return juggled.chats.map {
            Entry(id: $0.id, active: (juggled.indicators[$0.id] ?? .idle) != .idle)
        }
    }
}

/// Hosts the open session so it can swap for a neighbour in place: the new
/// session slides in from the side you swiped toward while the navigation
/// stack stays one level deep (Back still returns to Home).
struct SessionPagerHost: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var current: String
    @State private var forward = true
    @Environment(\.coverSessionsShown) private var coverSessionsShown
    @Environment(\.coverSessionSelection) private var coverSessionSelection

    init(chatId: String) {
        _current = State(initialValue: chatId)
    }

    var body: some View {
        ZStack {
            SessionView(chatId: current)
                .accessibilityHidden(coverSessionsShown)
                .id(current)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .move(edge: forward ? .trailing : .leading),
                    removal: .move(edge: forward ? .leading : .trailing)))
        }
        .clipped()
        .onAppear { coverSessionSelection?.wrappedValue = current }
        .onChange(of: current) { _, id in coverSessionSelection?.wrappedValue = id }
        .onChange(of: coverSessionSelection?.wrappedValue) { _, id in
            if let id, id != current { go(to: id) }
        }
        // The clip stops at the safe area, so the session's own background cannot reach under the status bar,
        // the header or the home indicator, and the system's black showed there: a hard band, worst in dark
        // mode. The host paints the theme colour to the screen edges, outside the clip.
        .background(Theme.bg.ignoresSafeArea())
        .environment(\.pageSession, page)
        .environment(\.switchToSession, { go(to: $0) })
    }

    private func page(_ direction: PageDirection) {
        let n = SessionPaging.neighbors(of: current, in: SessionPaging.entries(model: model, including: current))
        guard let target = direction == .next ? n.next : n.previous else {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.4)
            return
        }
        go(to: target, direction: direction)
    }

    private func go(to chatId: String, direction: PageDirection? = nil) {
        guard chatId != current else { return }
        let duration = SessionPaging.slideDuration(reduceMotion: reduceMotion)
        if let direction {
            // The swipe already resolved both the neighbour and the direction.
            forward = direction == .next
        } else if duration > 0 {
            let order = SessionPaging.entries(model: model, including: current)
            let from = order.firstIndex { $0.id == current }
            let to = order.firstIndex { $0.id == chatId }
            forward = (from ?? 0) <= (to ?? 0)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(duration > 0 ? .easeOut(duration: duration) : nil) { current = chatId }
    }
}

/// Makes a view the swipe handle: it follows the finger a little, then pages
/// on release; with nowhere to go it springs back.
struct PagerSwipe: ViewModifier {
    @Environment(\.pageSession) private var pageSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dx: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(x: reduceMotion ? 0 : dx)
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        guard !reduceMotion, pageSession != nil,
                              abs(value.translation.width) > abs(value.translation.height) else { return }
                        dx = value.translation.width * 0.35
                    }
                    .onEnded { value in
                        let w = value.translation.width, h = value.translation.height
                        let duration = SessionPaging.returnDuration(reduceMotion: reduceMotion)
                        withAnimation(duration > 0 ? .easeOut(duration: duration) : nil) { dx = 0 }
                        guard let pageSession, abs(w) > 60, abs(w) > abs(h) * 1.5 else { return }
                        pageSession(w < 0 ? .next : .previous)
                    }
            )
    }
}

extension View {
    func pagerSwipe() -> some View { modifier(PagerSwipe()) }
}
