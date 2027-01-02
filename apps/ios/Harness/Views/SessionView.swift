// Session screen — transcript + status strip + composer (or question panel
// while input is requested, replacing the composer like the desktop). Reading
// marks the chat seen (the synced LWW marker behind the green dot everywhere).

import SwiftUI
import UniformTypeIdentifiers

struct SessionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.pageSession) private var pageSession
    /// Open another session beside this one, or close this pane: set only on a Max-class iPhone (SplitScreen).
    @Environment(\.splitScreen) private var splitScreen
    /// Above the fold in laptop pose: draw the header strip here, with a back button (FoldPaneHeader).
    @Environment(\.foldPaneHeader) private var foldPaneHeader
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// iPhone Duo lying flat: chat left of the fold, Inspect right (DuoInspect).
    @Environment(\.duoFlat) private var duoFlat
    /// Flat Duo: bring the session list in beside this session, or put it away (HomeView).
    @Environment(\.toggleFlatList) private var toggleFlatList
    @Environment(\.toggleCoverSessions) private var toggleCoverSessions
    @Environment(\.coverSessionsShown) private var coverSessionsShown
    /// Beside the list: the session's page is lifted (ContentPlane).
    @Environment(\.liftedPlane) private var liftedPlane
    /// Flat Duo: the chat column's width, for the rounded seam at the fold.
    @State private var chatColumnWidth: CGFloat = 0
    @Environment(\.foldComposerFocus) private var foldComposerFocus
    /// iPhone Duo half open like a laptop: watch above the fold, act below it (DuoLaptop).
    @Environment(\.duoLaptop) private var duoLaptop
    /// Laptop pose: how far the keyboard reaches into this view, and the header strip's height.
    @State private var keyboardOverlap: CGFloat = 0
    /// Half open: the lower half shows the control pad until work is asked for.
    @State private var halfPanel: DuoHalfPanel = .controls
    @State private var paneHeaderHeight: CGFloat = 0
    /// Upright Duo: this view's top in the window (the fold is measured from the window's top).
    @State private var viewMinY: CGFloat = 0
    /// Flat Duo: where the chat column starts and where the window's middle (the fold) is, in global space.
    @State private var columnMinX: CGFloat = 0
    @State private var windowMidX: CGFloat = 0
    /// This device is an iPhone Duo (DuoChat): chips, diff card, status pill, two-line title.
    @AppStorage(DuoChat.foldableKey) private var duoChat = false
    @AppStorage(HomeUiMode.storageKey) private var uiModeRaw = HomeUiMode.zen.rawValue
    @AppStorage(HomeMovingPart.overridesStorageKey) private var uiPartOverridesRaw = ""
    /// The side the system's vertical bar stands on (the Duo's cover display), and the content's safe area.
    @State private var verticalBarEdge: HorizontalEdge?
    @State private var contentSafeInsets = EdgeInsets()
    let chatId: String

    /// Reserve the back button and native bar margins. Anchor the rest to the
    /// trailing edge so the title can use the space before the controls.
    private static let headerChromeInset: CGFloat = 2 * Theme.spaceLG + Theme.hitTarget + Theme.spaceSM
    private static let topFadeHeight: CGFloat = 28

    /// The view's own width, the only reliable basis for capping the principal
    /// toolbar item (its container proposes an unbounded width).
    @State private var viewWidth: CGFloat = 0
    @State private var headerWidth: CGFloat = 0

    /// Follow intent belongs to the session, independent of composer focus.
    @State private var scroll = ScrollState()
    @State private var attachmentDraft = AttachmentDraft()
    @State private var imageRecovery: SessionStore.ImageRecovery?
    @State private var pickingReplacementImages = false
    @State private var replacementImages: [PickedPhoto] = []
    @State private var recoveryError: String?
    /// When the question panel last gave way to the composer (`StopGuard`).
    @State private var questionClosedAtMs: Int64?
    @State private var hostLink: HostLink?
    @State private var openedArtifact: ArtifactPresentation?
    @State private var renamingSession = false
    @State private var renameChatId: String?
    @State private var renameTitle = ""
    @State private var showingCheckoutChanges = false
    @State private var githubLaunch: GitHubRepoLaunch?
    @State private var companionsSection: CompanionSection?
    @State private var activeSideChatId: String?


    /// On a Max (split screen available) every session draws its own compact header strip and the navigation
    /// bar is hidden. The bar's fixed-width header kept being evicted into the "…" menu in the narrow columns a
    /// Max uses (a session beside the list, or two panes of about 478pt), and on a landscape Max the bar is also
    /// a lot of lost height. iPhone Duo in laptop pose or lying flat draws the strip too: the bar shares its row
    /// with the status bar and Dynamic Island there, which clipped the title or evicted the whole header into "…".
    private var paneChrome: Bool {
        DuoChat.usesPaneHeader(splitScreen: splitScreen != nil,
                               foldPaneHeader: foldPaneHeader != nil,
                               flatSplit: flatSplit)
    }

    // Reuse the 44 pt pane controls without moving the composer to another
    // branch of the view tree when an iPhone rotates with its keyboard up.
    private var compactPhoneHeader: Bool {
        !paneChrome && !duoChat && verticalSizeClass == .compact && UIDevice.current.userInterfaceIdiom == .phone
    }

    /// Rename and paging are sibling controls: tapping an arrow must never rename.
    private func headerTitle(_ chat: Chat) -> some View {
        let showAuxiliary = Self.showsAuxiliaryHeaderControls()
        // The normal header needs only this chat. When status marks are shown,
        // use the same ordered chats for them and the counter, without ID lookups.
        let chats = SessionPaging.headerChats(showAuxiliary: showAuxiliary) {
            let _ = model.connectivity.pulse
            let sessions = JuggledSessions(model: model, limit: nil, including: chat.id)
            guard pageSession != nil else { return sessions.chats }
            return SessionPaging.pageSet(of: chat.id, in: sessions.chats) {
                (sessions.indicators[$0.id] ?? .idle) != .idle
            }
        }
        return headerControls(chat, showAuxiliary: showAuxiliary, chats: chats)
    }

    private var headerInset: CGFloat {
        DuoChat.headerInset(duoChat: duoChat, compactWidth: horizontalSizeClass == .compact, flat: duoFlat,
                            listToggle: toggleFlatList != nil, chrome: Self.headerChromeInset,
                            hitTarget: Theme.hitTarget)
    }

    /// A Duo shows a running turn as the pill above the composer, so the header's status dots step aside.
    private func pillShows(_ chat: Chat) -> Bool {
        duoChat && liveStatus(chat: chat) == .working && model.sendState(for: chat) == nil
            && model.connectivity.state == .connected
    }

    /// Auxiliary `< 1/12 >` pager buttons and multi-session status dot strips stay
    /// off the session header by default (`FrameSchedule.lean`:
    /// `clean_home_layout_has_zero_top_clutter`), leaving the full width for the
    /// session title and `project @ device` subtitle.
    nonisolated static func showsAuxiliaryHeaderControls(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        arguments.contains("-header-status-count")
    }

    private func headerControls(_ chat: Chat, showAuxiliary: Bool, chats: [Chat]) -> some View {
        return HStack(spacing: 4) {
            HStack(spacing: 3) {
                Button {
                    renameChatId = chat.id
                    renameTitle = chat.displayTitle
                    renamingSession = true
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(chat.displayTitle)
                            .font(Theme.sans(Theme.nameSize, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            // A Duo wraps a long title to a second line instead of cutting it.
                            .lineLimit(duoChat ? 2 : 1)
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: duoChat)
                        sessionHeaderLocation(chat: chat, model: model)
                            .font(Theme.sans(duoChat ? DuoType.small : Theme.metaSize))
                            .foregroundStyle(Theme.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Rename session")
                .accessibilityIdentifier("session-header")

                if showAuxiliary {
                    pagerControls(for: chat, pages: chats)
                }
            }
            .pagerSwipe()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("session-navigation-controls")
            if showAuxiliary, !pillShows(chat) {
                let available = headerWidth > 0 ? headerWidth : viewWidth - headerInset
                let maxVisible = SessionStatusWindow.visibleLimit(availableWidth: available, total: chats.count,
                                                                 hasPager: pageSession != nil && chats.count > 1)
                SessionStatusIndicators(current: chat.id, chats: chats, maxVisible: maxVisible)
            } else if !showAuxiliary {
                let mode = HomeHierarchyProfile.resolved(baseModeRaw: uiModeRaw, overridesRaw: uiPartOverridesRaw).effectiveMode
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(Motion.resort) {
                        let preset = HomeListControls.applyPreset(mode.flipped)
                        uiModeRaw = preset.modeRaw
                        uiPartOverridesRaw = preset.overridesRaw
                    }
                } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(mode == .developer ? Theme.text : Theme.textMuted)
                        .frame(width: Theme.hitTarget, height: Theme.hitTarget)
                        .glassEffect(.regular.interactive(), in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        showingCheckoutChanges = true
                    } label: {
                        Label("Checkout Changes", systemImage: "arrow.left.arrow.right")
                    }
                    .accessibilityIdentifier("menu-checkout-changes")
                    Button {
                        githubLaunch = GitHubRepoLaunch(initialKind: .issues, initialState: .all, initialNumber: nil)
                    } label: {
                        Label("GitHub Issues & PRs", systemImage: "arrow.triangle.pull")
                    }
                    .accessibilityIdentifier("menu-github-repository")
                    Button {
                        companionsSection = .terminals
                    } label: {
                        Label("Host Terminal", systemImage: "terminal")
                    }
                    .accessibilityIdentifier("menu-host-terminal")
                    Button {
                        companionsSection = .subagents
                    } label: {
                        Label("Subagents & Side Chats", systemImage: "person.2")
                    }
                    .accessibilityIdentifier("menu-companions")
                    Divider()
                    HomeExperienceMenuContent(uiModeRaw: $uiModeRaw, uiPartOverridesRaw: $uiPartOverridesRaw)
                }
                .accessibilityLabel("Toggle Zen or Developer mode")
                .accessibilityValue(mode.label)
                .accessibilityIdentifier("session-ui-mode")
            }
        }
        .onGeometryChange(for: CGFloat.self) { showAuxiliary ? $0.size.width : 0 } action: { headerWidth = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("session-header-controls")
    }

    /// A pane's header strip: the list toggle (one pane), title and project, and the split or close button.
    /// Swipe it to page to a neighbouring session.
    private func paneHeader(_ chat: Chat, controls: SplitScreenControls) -> some View {
        HStack(spacing: 8) {
            if foldPaneHeader != nil || flatSplit || compactPhoneHeader {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: Theme.hitTarget, height: Theme.hitTarget)
                        .contentShape(Rectangle())
                }
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.text)
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
                .accessibilityIdentifier(compactPhoneHeader ? "session-back" : (flatSplit && foldPaneHeader == nil ? "duo-flat-back" : "fold-back"))
            }
            if flatSplit, let toggleFlatList {
                Button(action: toggleFlatList) {
                    Image(systemName: "sidebar.leading")
                        .frame(width: Theme.hitTarget, height: Theme.hitTarget)
                        .contentShape(Rectangle())
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
                .buttonStyle(.plain)
                .accessibilityLabel("Show or hide the session list")
                .accessibilityIdentifier("duo-flat-toggle-list")
            }
            if duoLaptop == nil, let showList = foldPaneHeader?.showList {
                Button(action: showList) {
                    Image(systemName: "list.bullet")
                        .frame(width: Theme.hitTarget, height: Theme.hitTarget)
                        .contentShape(Rectangle())
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
                .buttonStyle(.plain)
                .accessibilityLabel("Show the session list")
                .accessibilityIdentifier("fold-show-list")
            }
            if let toggleList = controls.toggleList {
                Button(action: toggleList) {
                    Image(systemName: "sidebar.leading")
                        .frame(width: Theme.hitTarget, height: Theme.hitTarget)
                        .contentShape(Rectangle())
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
                .buttonStyle(.plain)
                .accessibilityLabel("Show or hide the session list")
                .accessibilityIdentifier("split-toggle-list")
            }
            headerTitle(chat)
            Spacer(minLength: 8)
            splitButtons(controls)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)  // the 44pt buttons set the strip's height
        .background(page)
    }

    @ViewBuilder
    private func splitButtons(_ controls: SplitScreenControls) -> some View {
        HStack(spacing: 6) {
            if let openBeside = controls.openBeside {
                Button(action: openBeside) {
                    Image(systemName: "rectangle.split.2x1")
                        .frame(width: Theme.hitTarget, height: Theme.hitTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Open another session beside this one")
                .accessibilityIdentifier("split-open-beside")
            }
            if let close = controls.close {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .frame(width: Theme.hitTarget, height: Theme.hitTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Close this pane")
                .accessibilityIdentifier("split-close-pane")
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(Theme.textMuted)
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
    }

    private var chat: Chat? {
        model.chat(id: chatId) ?? (model.demo?.chats ?? model.workspace?.chats)?.first { $0.id == chatId }
    }

    /// The transcript's row padding: beside the cover display's vertical bar the text takes the width the bar's
    /// column leaves (CoverLayout); everywhere else 20pt a side.
    private var transcriptRowInsets: CoverLayout.RowInsets {
        let compact = horizontalSizeClass == .compact
        guard compact, !flatSplit, !paneChrome else { return .standard }
        let edge = CoverLayout.barEdge(reported: verticalBarEdge, duo: duoChat, compactWidth: compact,
                                       leadingInset: contentSafeInsets.leading,
                                       trailingInset: contentSafeInsets.trailing)
        return CoverLayout.rowInsets(barEdge: edge,
                                     barInset: edge == .leading ? contentSafeInsets.leading : contentSafeInsets.trailing)
    }

    /// iPhone Duo lying flat, this session alone on the screen: chat and Inspect split at the fold.
    private var flatSplit: Bool { (duoFlat || DuoChat.demoFlat) && splitScreen == nil }

    /// The session's page: lifted beside the list, and on a flat Duo, where Inspect is the column beside it.
    private var page: Color { Theme.sessionPage(lifted: liftedPlane || flatSplit) }

    private var chatSpace: Space? {
        guard let spaceId = chat?.spaceId else { return nil }
        return model.spaces.first { $0.id == spaceId }
    }

    var body: some View {
        Group {
            if let chat, let store = model.sessionStore(for: chat) {
                // Max: the header strip sits above everything the content draws (its top fade, rows scrolling
                // under it), so it is neither dimmed nor overlapped, and the content is clipped to its own
                // rectangle.
                VStack(spacing: 0) {
                    if paneChrome {
                        paneHeader(chat, controls: splitScreen ?? SplitScreenControls())
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { paneHeaderHeight = $0 }
                        Group {
                            if let duoLaptop, splitScreen == nil {
                                laptopContent(chat: chat, store: store, layout: duoLaptop)
                            } else {
                                content(chat: chat, store: store)
                            }
                        }
                        .clipped()
                    } else {
                        if compactPhoneHeader {
                            // The table draws outside its bounds for the portrait
                            // bar fade. Keep the opaque landscape bar above it.
                            paneHeader(chat, controls: SplitScreenControls())
                                .zIndex(1)
                        }
                        // Not clipped: the content's background and header cover reach under the status bar.
                        content(chat: chat, store: store)
                    }
                }
                // The clip above also cuts off the content's own background, which reaches under the side and
                // bottom safe areas; without this the system's backing showed there (white, or black in dark
                // mode). Painted outside the clip, to the screen edges.
                .background { if paneChrome { page.ignoresSafeArea() } }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewWidth = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { viewMinY = $0 }
            } else {
                VStack(spacing: 12) {
                    HarnessPulse()
                    Text("Opening session…")
                        .font(Theme.sans(12))
                        .foregroundStyle(Theme.textFaint)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(page)
            }
        }
        .navigationTitle(chat?.displayTitle ?? "Session")  // feeds the back menu
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)  // the leading header owns the bar
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(paneChrome || compactPhoneHeader ? .hidden : .automatic, for: .navigationBar)
        .toolbar {
            if !paneChrome, let toggleCoverSessions {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: toggleCoverSessions) {
                        Label(coverSessionsShown ? "Close sessions" : "Show sessions",
                              systemImage: coverSessionsShown ? "xmark" : "sidebar.trailing")
                    }
                    .accessibilityIdentifier("duo-cover-toggle-sessions")
                    .accessibilityValue(coverSessionsShown ? "Expanded" : "Collapsed")
                }
            }
            if !paneChrome, let toggleFlatList {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: toggleFlatList) {
                        Image(systemName: "sidebar.leading")
                            .fontWeight(.semibold)
                    }
                    .accessibilityLabel("Show or hide the session list")
                    .accessibilityIdentifier("duo-flat-toggle-list")
                }
            }
            if !paneChrome, let chat {
                // Tap the session header to rename — model/effort changes
                // moved into the composer's picker chips.
                ToolbarItem(placement: .topBarTrailing) {
                    headerTitle(chat)
                        // Claim the remaining bar width: the title expands before
                        // the fixed-size navigation and status marks. The title and
                        // pager carry their own swipe (headerControls).
                        // A folded Duo's back button is in the side bar, so the title can start at the edge.
                        .frame(width: max(140, viewWidth - headerInset),
                               alignment: .leading)
                }
                // Bare text on the bar, not a glass capsule.
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .alert("Rename session", isPresented: $renamingSession) {
            TextField("Session name", text: $renameTitle)
                .accessibilityIdentifier("session-rename-title")
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let renameChatId {
                    model.rename(chatId: renameChatId, title: renameTitle)
                }
            }
            .disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("This name is shared across your devices.")
        }
        .sheet(isPresented: $showingCheckoutChanges) {
            if let chat {
                CheckoutChangesSheet(chat: chat)
            }
        }
        .sheet(item: $githubLaunch) { launch in
            if let chat {
                GitHubRepositorySheet(chat: chat, launch: launch)
            }
        }
        .sheet(item: $companionsSection) { section in
            if let chat {
                SessionCompanionsSheet(chat: chat, initialSection: section) { openedId in
                    companionsSection = nil
                    activeSideChatId = openedId
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { activeSideChatId != nil },
            set: { if !$0 { activeSideChatId = nil } }
        )) {
            if let sideId = activeSideChatId {
                NavigationStack {
                    SessionView(chatId: sideId)
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .harnessAppearance()
            }
        }
        .sheet(item: $openedArtifact) { item in
            let host = chat.flatMap { model.sessionStore(for: $0)?.hostDeviceId } ?? chat?.deviceId
            ArtifactSheetView(artifact: item, hostDeviceId: host)
        }
        .onAppear {
            model.attachSessionView(chatId: chatId)
            model.markSeen(chatId: chatId)
            #if DEBUG
            // Screenshot rig: open on Inspect (the wide Duo swaps the list for it).
            if model.demo != nil, ProcessInfo.processInfo.arguments.contains("-duo-inspect") {
                InspectState.of(chatId).open = true
            }
            if model.demo != nil, ProcessInfo.processInfo.arguments.contains("-github-dashboard"), githubLaunch == nil {
                githubLaunch = GitHubRepoLaunch(initialKind: .issues, initialState: .all, initialNumber: nil)
            }
            #endif
        }
        .onDisappear {
            model.markSeen(chatId: chatId)
            model.releaseSessionStore(chatId: chatId)
        }
    }


    /// Use the same page set and action as swiping, with explicit, separate hit targets.
    @ViewBuilder
    private func pagerControls(for chat: Chat, pages: [Chat]) -> some View {
        if let pageSession,
           let place = SessionPaging.position(of: chat.id, inPageSet: pages) {
            HStack(spacing: 0) {
                pageButton(.previous, enabled: place.index > 1, action: pageSession)
                Text("\(place.index)/\(place.count)")
                    .monospacedDigit()
                    .foregroundStyle(Theme.textFaint)
                    .accessibilityLabel("Session \(place.index) of \(place.count)")
                    .accessibilityIdentifier("session-page-position")
                pageButton(.next, enabled: place.index < place.count, action: pageSession)
            }
            .font(.system(size: 10, weight: .semibold))
            .fixedSize()
        }
    }

    private func pageButton(_ direction: PageDirection, enabled: Bool,
                            action: @escaping (PageDirection) -> Void) -> some View {
        let previous = direction == .previous
        return Button { action(direction) } label: {
            Image(systemName: previous ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
                .frame(width: 28, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .accessibilityLabel(previous ? "Previous session" : "Next session")
        .accessibilityIdentifier(previous ? "session-page-previous" : "session-page-next")
    }

    /// The computer the chat runs on, as the question and proposal cards name it; empty when unknown.
    private func questionHost(chat: Chat, store: SessionStore) -> String {
        model.knownDeviceName(store.hostDeviceId ?? chat.deviceId) ?? ""
    }

    /// Approve answers the open question with its first option; nil while nothing waits for approval.
    private func approveAction(_ store: SessionStore) -> (() -> Void)? {
        guard let request = store.openInputRequest,
              McpProposalPhone.phoneCanAnswer(requestId: request.requestId, questions: request.questions),
              let answers = QuickActions.approval(request.questions) else {
            return nil
        }
        return { store.respondInput(requestId: request.requestId, answers: answers) }
    }

    private func inspectModel(_ store: SessionStore) -> InspectModel {
        InspectModel.build(store.entries,
                           source: model.demo != nil ? DemoInspectSource() as InspectDetailSource : LiveInspectSource())
    }

    /// Upright (half open, the fold across): the chat above the hinge with the composer parked on it, Inspect
    /// below. Typing, the keyboard takes the lower half: a one-line status strip and the composer sit right
    /// above it and Inspect steps aside.
    private func laptopContent(chat: Chat, store: SessionStore, layout: DuoLaptopLayout) -> some View {
        let status = liveStatus(chat: chat)
        let running = status == .working
        let typing = keyboardOverlap > 0
        let inspect = InspectState.of(chat.id)
        let inspectModel = inspectModel(store)
        // The fold, measured from this view's top (the header shares the status bar's row).
        let upper = max(200, layout.top - viewMinY - paneHeaderHeight)
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                TranscriptView(store: store, chatId: chat.id, scroll: scroll, cwd: chat.cwd,
                               onHostLink: { hostLink = $0 },
                               onOpenArtifact: { openedArtifact = $0 }, chat: chat, runLive: running,
                               hostName: model.deviceName(store.hostDeviceId ?? chat.deviceId),
                               deviceName: { model.knownDeviceName($0) },
                               duoChat: duoChat,
                               inspectDiff: { summary in
                                   inspect.segment = .diff
                                   inspect.selectedFile = summary.files.first
                                   halfPanel = .work
                                   UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                               },
                               inspectTool: { tool in
                                   inspect.show(tool)
                                   halfPanel = .work
                                   UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                               })
                    .frame(maxHeight: .infinity)
                    .clipped()
                // Below the transcript, not over it: no text runs under the chips.
                runPill(chat: chat, store: store)
                if typing {
                    DuoStatusStrip(model: inspectModel, activity: DuoStatusStrip.activity(inspectModel, running: running)) {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .transition(.opacity)
                }
                companionBar(chat: chat, store: store)
                composerDock(chat: chat, store: store, running: running)
            }
            // Parked on the hinge; typing, it follows the keyboard.
            .frame(height: typing ? nil : upper)
            .frame(maxHeight: typing ? .infinity : nil)
            if !typing {
                Color.clear.frame(height: layout.gap)
                if halfPanel == .controls {
                    DuoControlPad(running: running) { control in
                        switch control {
                        case .stop: store.sendInterrupt()
                        case .talk: DuoComposerFocus.shared.request(chat.id)
                        case .showChanges, .terminal:
                            if let segment = control.segment { inspect.segment = segment }
                            halfPanel = .work
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
                } else {
                    InspectCard(model: inspectModel, state: inspect, title: true,
                                close: { halfPanel = .controls },
                                approve: approveAction(store),
                                askForChanges: { DuoComposerFocus.shared.request(chat.id) })
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .padding(.bottom, keyboardOverlap)
        .modifier(KeyboardOverlap(overlap: $keyboardOverlap))
        .background(page.ignoresSafeArea())
        .accessibilityIdentifier("laptop-session")
    }

    private func composerDock(chat: Chat, store: SessionStore, running: Bool) -> some View {
        Group {
            if let request = store.openInputRequest {
                VStack(spacing: 0) {
                    // The question replaces the composer, so keep its jump action in the dock.
                    if scroll.showJump {
                        ComposerJumpButton(scroll: scroll)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, 16)
                    }
                    QuestionPanel(
                        requestId: request.requestId,
                        questions: request.questions,
                        respond: { requestId, answers in
                            // Never an MCP server proposal: only its host may answer it.
                            guard McpProposalPhone.phoneCanAnswer(requestId: requestId,
                                                                  questions: request.questions) else { return }
                            store.respondInput(requestId: requestId, answers: answers)
                        },
                        onDismiss: {
                            model.dismissInput(
                                chatId: chat.id,
                                deviceId: store.hostDeviceId ?? chat.deviceId,
                                requestId: request.requestId,
                                store: store
                            )
                        },
                        hostName: questionHost(chat: chat, store: store),
                        sent: QuestionOutcomes.latest(for: request.requestId, deviceId: store.deviceId,
                                                      in: store.questionCommands),
                        proposal: McpProposalPhone.card(for: request.requestId, in: store.entries,
                                                        host: questionHost(chat: chat, store: store))
                    )
                }
            } else {
                ComposerView(store: store, chat: chat, runLive: running,
                             attachmentDraft: attachmentDraft, transcriptScroll: scroll,
                             questionClosedAtMs: questionClosedAtMs,
                             onOpenPullRequest: { pr in
                                 githubLaunch = GitHubRepoLaunch(
                                     initialKind: .pulls,
                                     initialState: .all,
                                     initialNumber: UInt64(pr.number)
                                 )
                             })
                    .id(chat.id)
            }
        }
        .padding(.bottom, compactPhoneHeader ? 2 : 8)
    }

    @ViewBuilder
    private func runPill(chat: Chat, store: SessionStore) -> some View {
        if pillShows(chat) {
            HStack(spacing: 8) {
                RunStatusPill(chatId: chat.id, startedAtMs: sessionStartedAt(chat: chat),
                              onStop: { store.sendInterrupt() })
                // The turn's steps and agents beside it, a separate tap from the pill's Stop.
                AgentWorkChip(store: store, glass: true)
                ContextRing(store: store, glass: true)
            }
                .padding(.leading, 16)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("run-status-row")
        }
        // A refusal still matters after the run pill goes away or a question replaces the composer.
        if let message = store.stopFailure {
            ComposerErrorNotice(message: message)
                .padding(.horizontal, 24)
                .padding(.bottom, 6)
                .accessibilityIdentifier("stop-outcome-notice")
        }
    }

    private func content(chat: Chat, store: SessionStore) -> some View {
        let status = liveStatus(chat: chat)
        // The composer owns real layout space. The transcript's viewport ends
        // above it, so keyboard and glass morphs cannot cover the last row.
        let flat = flatSplit
        let inspect = InspectState.of(chat.id)
        let inspectModel = flat ? inspectModel(store) : InspectModel()
        // Wide: Inspect takes the list's place once opened; until then the chat keeps a reading width.
        let inspectOpen = flat && inspect.open
        // Flat Duo: two equal halves meet at the fold. The chat column keeps its place in the tree whether or
        // not Inspect shows, so the transcript (and its scroll) survives the keyboard and the fold.
        return HStack(spacing: 0) {
        VStack(spacing: 0) {
            TranscriptView(store: store, chatId: chat.id, scroll: scroll, cwd: chat.cwd,
                           onHostLink: { hostLink = $0 },
                           onOpenArtifact: { openedArtifact = $0 }, chat: chat, runLive: status == .working,
                           hostName: model.deviceName(store.hostDeviceId ?? chat.deviceId),
                           deviceName: { model.knownDeviceName($0) },
                           duoChat: duoChat,
                           inspectDiff: flat ? { summary in
                               withAnimation(Motion.collapse) {
                                   inspect.segment = .diff
                                   inspect.selectedFile = summary.files.first
                                   inspect.open = true
                               }
                           } : nil,
                           inspectTool: flat ? { tool in withAnimation(Motion.collapse) { inspect.show(tool) } } : nil,
                           rowInsets: transcriptRowInsets)
                .sheet(item: $hostLink) { link in
                    let host = store.hostDeviceId ?? chat.deviceId
                    HostLinkSheet(link: link, deviceId: host, deviceName: model.deviceName(host)) { [owner = attachmentDraft] review in
                        guard owner === attachmentDraft, chat.id == chatId, store.chatId == chat.id,
                              (store.hostDeviceId ?? chat.deviceId) == host,
                              store.openInputRequest == nil, !owner.loading, owner.pageReview == nil else { return false }
                        owner.pageReview = review
                        return true
                    }
                }
                .overlay {
                    if store.entries.isEmpty, store.pendingSends.isEmpty,
                       chat.lastMessageAt != nil {
                        TranscriptSkeleton().background(page)
                    }
                }
                .motionAnimation(Motion.fadeQuick, value: store.entries.isEmpty)
                .overlay(alignment: .leading) {
                    // Swipe in from the edge to go back; the pager owns the rest of the width.
                    if duoChat, horizontalSizeClass == .compact { EdgeSwipeBack { dismiss() } }
                }
            VStack(spacing: 0) {
                // A Duo's running turn: the pill row, in layout above the composer. It floated over the
                // transcript, and text ran under and between the glass chips.
                runPill(chat: chat, store: store)
                // A Duo's running turn is the pill; the strip shows only sends and connection trouble there.
                let sendState = model.sendState(for: chat)
                let needsRecovery = store.imageRecovery(now: nowMs()) != nil
                if needsRecovery || sendState != nil || model.connectivity.state != .connected
                    || status == .errored || (!duoChat && (verticalSizeClass != .compact || status == .working)) {
                    statusStrip(chat: chat, status: status, store: store)
                        .allowsHitTesting(needsRecovery || sendState == .failed || sendState == .waiting)
                        // The turn's steps and agents, then the context ring, at the strip's far end (the
                        // desktop footer's order); they take taps, the strip doesn't.
                        .overlay(alignment: .trailing) {
                            HStack(spacing: 4) {
                                AgentWorkChip(store: store)
                                ContextRing(store: store)
                            }
                            .padding(.trailing, 20)
                        }
                }
                companionBar(chat: chat, store: store)
                composerDock(chat: chat, store: store, running: status == .working)
            }
            .motionAnimation(Motion.fadeQuick, value: pillShows(chat))
            .background {
                // Soften the transition as a message scrolls beneath the
                // dock. The card supplies its own glass and the status row
                // stays legible even high above a multiline draft.
                let fade: CGFloat = verticalSizeClass == .compact ? 0 : 24
                Rectangle()
                    .fill(reduceTransparency ? AnyShapeStyle(page) : AnyShapeStyle(.ultraThinMaterial))
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                .frame(height: fade)
                            Color.black
                        }
                    }
                    .overlay(alignment: .bottom) {
                        // Blend into the page behind the home indicator.
                        LinearGradient(colors: [page.opacity(0), page],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: fade)
                    }
                    .padding(.top, -fade)
                    .ignoresSafeArea(.container, edges: .bottom)
                    .allowsHitTesting(false)
            }
        }
        // Keep cover-display text and the attachment circle away from the physical
        // left edge, without moving the content into the system's right-side rail.
        .padding(.leading, CoverLayout.contentLeadingInset(duo: duoChat,
                    compactWidth: horizontalSizeClass == .compact, paneChrome: paneChrome, flat: flat))
        // Wide, beside the list: a reading width. With Inspect: the chat column ends on the fold (the window's
        // middle), not the middle of what the side bar leaves.
        .frame(maxWidth: flat && !inspectOpen ? DuoV3.readingWidth + 48 : nil)
        .frame(maxWidth: flat && !inspectOpen ? .infinity : nil)
        .frame(width: inspectOpen && windowMidX - columnMinX > 240 ? windowMidX - columnMinX : nil)
        .frame(maxWidth: inspectOpen ? nil : .infinity)
        // Flat: the chat is the lifted page; Inspect beside it is the chrome it rounds against at the fold.
        .environment(\.liftedPlane, liftedPlane || flat)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chatColumnWidth = $0 }
            if inspectOpen {
                // No divider: the chat page's rounded seam (below) draws the edge.
                InspectCard(model: inspectModel, state: inspect,
                            close: { withAnimation(Motion.collapse) { inspect.open = false } },
                            approve: approveAction(store),
                            askForChanges: { DuoComposerFocus.shared.request(chat.id) })
                    .frame(maxWidth: .infinity)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(page.ignoresSafeArea())
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { contentSafeInsets = $0 }
        .onVerticalBarEdgeChange { verticalBarEdge = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            columnMinX = frame.minX
            // The fold is the window's middle; the side bar's column is outside this view's frame.
            let window = UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            windowMidX = window.map { $0.bounds.midX } ?? frame.midX
        }
        .overlay(alignment: .top) {
            #if DEBUG
            if model.demo != nil, ProcessInfo.processInfo.arguments.contains("-image-drop-fixture") {
                ImageDropFixture()
            }
            #endif
        }
        .onDrop(of: [UTType.image], isTargeted: Binding(
            get: { attachmentDraft.targeted },
            set: { attachmentDraft.targeted = $0 }
        )) { providers in
            guard store.openInputRequest == nil else { return false }
            return attachmentDraft.receive(providers)
        }
        .overlay {
            if attachmentDraft.targeted, attachmentDraft.canImport, store.openInputRequest == nil {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Theme.text.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(8)
                    .overlay(alignment: .bottom) {
                        Text("Drop images to attach")
                            .font(Theme.sans(14, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .padding(12)
                            .background(page, in: Capsule())
                            .padding(.bottom, 90)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .leading) {
            GeometryReader { geometry in
                // The bar stays opaque so the header never collides with rows
                // scrolling under it; the fade lives just below the bar.
                VStack(spacing: 0) {
                    page.frame(height: geometry.safeAreaInsets.top)
                    LinearGradient(stops: [
                        .init(color: page, location: 0),
                        .init(color: page.opacity(0.85), location: 0.35),
                        .init(color: page.opacity(0.45), location: 0.7),
                        .init(color: page.opacity(0), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                        .frame(height: compactPhoneHeader ? 0 : Self.topFadeHeight)
                }
                .offset(y: -geometry.safeAreaInsets.top)
            }
            // Flat with Inspect open beside it: the chat's own bar, so Inspect keeps its tone up to the screen's top.
            .frame(width: inspectOpen && chatColumnWidth > 0 ? chatColumnWidth : nil)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay(alignment: .leading) {
            // The chat's page rounds at the fold, over its bar too (ContentPlane).
            if inspectOpen, chatColumnWidth > 0 {
                Color.clear.frame(width: chatColumnWidth).seam(.trailing, chrome: Theme.surface)
            }
        }
        .themedPhotosPicker(isPresented: $pickingReplacementImages, selection: $replacementImages,
                            orderedLimit: imageRecovery?.refs.count)
        .onChange(of: replacementImages) { _, selected in
            guard !selected.isEmpty, let recovery = imageRecovery else { return }
            replacementImages = []
            Task { @MainActor in
                defer { imageRecovery = nil }
                do {
                    var transfers: [AttachmentTransfer] = []
                    for item in selected {
                        guard let bytes = try await item.loadTransferable(type: Data.self),
                              let image = StagedAttachment.stage(data: bytes) else {
                            recoveryError = "Choose supported images under 24 MB. The message has not been resent."
                            return
                        }
                        transfers.append(AttachmentTransfer(uploadId: image.id, name: image.name, data: image.data))
                    }
                    guard imageRecovery?.id == recovery.id else { return }
                    store.remoteControlGate = model.composerGate(for: chat, store: store)
                    try store.recoverImages(recovery, transfers: transfers)
                } catch {
                    recoveryError = error.localizedDescription
                }
            }
        }
        .alert("Couldn't reattach images", isPresented: Binding(
            get: { recoveryError != nil }, set: { if !$0 { recoveryError = nil } }
        )) {
            Button("OK", role: .cancel) { recoveryError = nil }
        } message: {
            Text(recoveryError ?? "")
        }
        .onChange(of: chatId) { _, _ in
            imageRecovery = nil
            hostLink = nil
            attachmentDraft = AttachmentDraft()
            questionClosedAtMs = nil
        }
        .onChange(of: store.openInputRequest?.requestId) { old, new in
            if old != nil, new == nil { questionClosedAtMs = nowMs() }
        }
        .motionAnimation(Motion.fadeQuick, value: store.openInputRequest?.requestId)
    }

    private func liveStatus(chat: Chat) -> SessionStatus? {
        if let demo = model.demo {
            return effectiveStatus(demo.sessions[chat.id], now: nowMs())
        }
        return effectiveStatus(model.workspace?.sessions[chat.id], now: nowMs())
    }

    /// Reserved 24pt status strip (shell.rs render_status_strip) — Working
    /// shows the accent spinner + rotating flavour word + elapsed; Errored
    /// shows "Run failed"; the strip always reserves its height so the
    /// composer never shifts. An unadopted send's truth takes precedence:
    /// "Sending…" (healthy, within the 2-minute grace), "Queued — will send
    /// automatically" (degraded path — no fake progress), "Waiting for Mac to
    /// start it" (past the grace, still pending in the doc), or "Not
    /// delivered — tap to retry" once no command for it can run.
    private func statusStrip(chat: Chat, status: SessionStatus?, store: SessionStore) -> some View {
        // Ticks once a second only while something on the strip is timed: the Working elapsed counter, a
        // pending send's grace, or the reconnect countdown. An idle open chat repaints nothing.
        let timed = status == .working || model.sendState(for: chat) != nil
            || model.connectivity.state != .connected
        return TimelineView(.animation(minimumInterval: 1, paused: !timed)) { _ in
            let recovery = store.imageRecovery(now: nowMs())
            HStack(spacing: 6) {
                switch (recovery, model.sendState(for: chat)) {
                case (let recovery?, _):
                    Button {
                        imageRecovery = recovery
                        pickingReplacementImages = true
                    } label: {
                        Text(recovery.refs.count == 1 ? "Not delivered — reattach image" : "Not delivered — reattach \(recovery.refs.count) images")
                            .font(Theme.sans(11))
                            .foregroundStyle(Theme.danger)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.composerGate(for: chat, store: store).maySubmit)
                    .accessibilityIdentifier("reattach-send-images")
                    .accessibilityHint("Choose replacement photos to resend the original message.")
                case (nil, .failed?):
                    Button {
                        store.retryDelivery()
                    } label: {
                        Text("Not delivered — tap to retry")
                            .font(Theme.sans(11))
                            .foregroundStyle(Theme.danger)
                    }
                    .buttonStyle(.plain)
                case (nil, .waiting?):
                    // Still pending in the doc: the host can start it at any
                    // time (#413). Tapping re-checks delivery; it never sends
                    // a second copy of a command that can still run.
                    Button {
                        store.retryDelivery()
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Theme.warning)
                                .frame(width: 5, height: 5)
                            Text(waitingLabel(chat: chat, store: store))
                                .font(Theme.sans(11))
                                .foregroundStyle(Theme.textMuted)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                case (nil, .queued?):
                    Circle()
                        .fill(Theme.warning)
                        .frame(width: 5, height: 5)
                    Text("Queued — will send automatically")
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.warning.opacity(0.9))
                case (nil, .sending?):
                    // The percent tracks the REAL relay transfer (escort
                    // bytes committed to the host), not just local staging.
                    if let progress = store.transferProgress {
                        Text("Uploading… \(Int(progress * 100))%")
                            .font(Theme.sans(11))
                            .foregroundStyle(Theme.textMuted)
                            .monospacedDigit()
                    } else {
                        Text("Sending…")
                            .font(Theme.sans(11))
                            .foregroundStyle(Theme.textMuted)
                    }
                case (nil, nil):
                    switch model.connectivity.state {
                    case .offline:
                        Circle().fill(Theme.warning).frame(width: 5, height: 5)
                        Text("Offline — sends are saved")
                            .font(Theme.sans(Theme.metaSize)).foregroundStyle(Theme.textMuted)
                    case .reconnecting:
                        ProgressView().controlSize(.mini).tint(Theme.textMuted)
                        Text(reconnectingLabel)
                            .font(Theme.numeric(Theme.metaSize)).foregroundStyle(Theme.textMuted)
                    case .connected:
                        let hostId = store.hostDeviceId ?? chat.deviceId
                        if model.hostStatus(hostId) == .offline {
                            Circle().fill(Theme.warning).frame(width: 5, height: 5)
                            Text("\(model.deviceName(hostId)) is offline")
                                .font(Theme.sans(Theme.metaSize)).foregroundStyle(Theme.textMuted)
                                .lineLimit(1)
                        } else if model.connectivity.degradedChats.contains(chat.id) {
                            ProgressView().controlSize(.mini).tint(Theme.textMuted)
                            Text("Reconnecting…")
                                .font(Theme.sans(Theme.metaSize)).foregroundStyle(Theme.textMuted)
                        } else {
                            normalStatus(chat: chat, status: status, store: store)
                        }
                    }
                }
            }
            .frame(height: recovery == nil ? 24 : 44)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 26)  // aligns with the composer's text start
        }
    }

    @ViewBuilder
    private func companionBar(chat: Chat, store: SessionStore) -> some View {
        let allChats = model.demo?.chats ?? model.workspace?.chats ?? []
        let terminals = HostTerminalStore.shared.sessions(for: chat.id)
        let state = CompanionStripState.resolve(
            chat: chat,
            allChats: allChats,
            entries: store.entries,
            terminals: terminals
        )
        let isDeveloper = HomeHierarchyProfile.resolved(
            baseModeRaw: uiModeRaw,
            overridesRaw: uiPartOverridesRaw
        ).effectiveMode == .developer
        CompanionStripView(
            state: state,
            // In phone landscape the keyboard can leave only a line for
            // the reply. The header menu still offers Host Terminal.
            showNewTerminalButton: isDeveloper && state.terminals == 0 && verticalSizeClass != .compact,
            onSelect: { section in companionsSection = section },
            onNewTerminal: {
                companionsSection = .terminals
                Task { @MainActor in
                    _ = try? await HostTerminalStore.shared.openTerminal(chat: chat, model: model)
                }
            }
        )
    }

    /// "Waiting for Mac to start it · sent 9m 57s ago". The age counts from the original
    /// submission, which a retry keeps; only the delivery grace restarts.
    private func waitingLabel(chat: Chat, store: SessionStore) -> String {
        let host = model.deviceName(store.hostDeviceId ?? chat.deviceId)
        let sent = store.pendingSends.map(\.at).min() ?? nowMs()
        let age = Motion.formatElapsed((nowMs() - sent) / 1000)
        let what = SendState.waitingStatusCopy(
            hostName: host,
            phoneOnline: model.connectivity.state != .offline,
            hasAttachments: store.transferProgress != nil
        )
        return "\(what) · sent \(age) ago"
    }

    private var reconnectingLabel: String {
        guard let retryAt = model.connectivity.retryAt else { return "Reconnecting…" }
        let secs = Int(retryAt.timeIntervalSinceNow.rounded(.up))
        return secs > 1 ? "Reconnecting in \(secs)s…" : "Reconnecting…"
    }

    @ViewBuilder
    private func normalStatus(chat: Chat, status: SessionStatus?, store: SessionStore) -> some View {
        Group {
                switch status {
                case .working:
                    WorkingSpinner()
                    let startedAt = sessionStartedAt(chat: chat)
                    let elapsed = (nowMs() - startedAt) / 1000
                    Text("\(Motion.flavourWord(seed: Motion.flavourSeed(chat.id), elapsedSecs: elapsed))…")
                        .font(Theme.sans(12))
                        .foregroundStyle(Theme.textMuted)
                    Text(Motion.formatElapsed(elapsed))
                        .font(Theme.numeric(Theme.metaSize))
                        .foregroundStyle(Theme.textMuted)
                    // The timer counts the run; a prompt that sat waiting
                    // for its host says how long, after it (#413).
                    if let waited = turnWaitSecs(entries: store.entries, turnStartedAt: turnStartedAt(chat: chat)) {
                        Text("· waited \(Motion.formatElapsed(waited)) to start")
                            .font(Theme.sans(11))
                            .foregroundStyle(Theme.textFaint)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                case .errored:
                    Text("Run failed")
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.danger)
                default:
                    EmptyView()
                }
        }
    }

    /// The host's start of this turn only, without the timer's fallbacks.
    private func turnStartedAt(chat: Chat) -> Int64? {
        (model.demo?.sessions[chat.id] ?? model.workspace?.sessions[chat.id])?.startedAt
    }

    private func sessionStartedAt(chat: Chat) -> Int64 {
        let row = model.demo?.sessions[chat.id] ?? model.workspace?.sessions[chat.id]
        return row?.startedAt ?? row?.updatedAt ?? nowMs()
    }
}
