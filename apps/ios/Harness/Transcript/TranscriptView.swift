// Block-granularity transcript with a single owner for follow intent.
// UIKit owns row reuse and scrolling; SwiftUI owns message presentation.
import SwiftUI

struct TranscriptView: View {
    let store: SessionStore
    let chatId: String
    let scroll: ScrollState
    /// The chat's folder on its host, for workspace-relative links.
    var cwd: String? = nil
    /// A tapped link that only opens on the host computer.
    var onHostLink: (HostLink) -> Void = { _ in }
    /// A tapped CodeGraff hosted artifact card.
    var onOpenArtifact: (ArtifactPresentation) -> Void = { _ in }
    /// The chat this transcript shows, and whether a turn is running in it: the reconnect row's
    /// Resume needs the chat's own agent and model, and waits for a running turn.
    var chat: Chat? = nil
    var runLive = false
    /// The name of the computer the chat runs on, for the reconnect row and sheet. Passed in, so
    /// the transcript needs no app model in its environment.
    var hostName = "the execution device"
    /// A device's name, or nil when the phone doesn't know it: who answered a question.
    var deviceName: (String) -> String? = { _ in nil }
    /// iPhone Duo: tool groups as chips with a diff card (DuoChat).
    var duoChat = false
    /// Open a group's changes in the Inspect pane, where there is one.
    var inspectDiff: ((DiffSummary) -> Void)? = nil
    /// Open one tool call in the Inspect pane (flat Duo).
    var inspectTool: ((ToolItem) -> Void)? = nil
    /// Row padding, and how far the transcript reaches past the safe area beside a vertical bar (CoverLayout).
    var rowInsets: CoverLayout.RowInsets = .standard

    static let maxContentWidth: CGFloat = 736
    static let stickThreshold: CGFloat = 70
    static let jumpThreshold: CGFloat = 140
    @State private var veils = VeilStore()
    @State var folds = ToolGroupFolds()
    @State private var visualCache = VisualCache()
    @State private var userExpansionHeights: [String: CGFloat] = [:]
    @State private var reauthRequest: AgentReauthRequest?
    /// Typed run-error rows whose Retry was sent: each sends once.
    @State private var retriedRows: Set<String> = []
    /// Beside another column the page is lifted (ContentPlane).
    @Environment(\.liftedPlane) private var liftedPlane
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let allRows = store.transcriptCache.rows(revision: store.revision,
                                              entries: store.entries,
                                              pendingSends: store.pendingSends)
        let rows = scroll.tailWindow(allRows)
        let runway = store.lastSubmittedMessageId
        let earlierErrors = Self.earlierReauthRows(rows)
        NativeTranscriptTable(rows: rows, hiddenRows: allRows.count - rows.count,
            streaming: store.entries.last?.status == .streaming,
            scroll: scroll, runwayID: runway,
            expansionHeight: runway.flatMap { userExpansionHeights[$0] } ?? 0,
            bottomSpacing: verticalSizeClass == .compact ? 8 : 24,
            reduceMotion: reduceMotion,
            configurationID: store.expandedUserMessages.hashValue ^ dynamicTypeSize.hashValue
                ^ colorScheme.hashValue ^ duoChat.hashValue ^ (inspectDiff != nil).hashValue
                ^ (inspectTool != nil).hashValue &* 31 ^ rowInsets.hashValue) { row in
                AnyView(rowView(row, earlier: earlierErrors.contains(row.id))
                    .modifier(TranscriptTailProbe(rowID: row.id,
                        isTail: row.id == rows.last?.id || (row.entryId == runway && row.turnStart),
                        chatId: chatId))
                    .environment(\.dynamicTypeSize, dynamicTypeSize)
                    .environment(\.colorScheme, ThemeStore.shared.colorScheme)
                    .environment(\.duoChat, duoChat)
                    .environment(\.inspectDiff, inspectDiff)
                    .environment(\.inspectTool, inspectTool)
                    .environment(\.openURL, OpenURLAction { url in
                        guard let link = HostLink.classify(url, cwd: cwd) else { return .systemAction }
                        onHostLink(link)
                        return .handled
                    }))
            }
            // Beside a vertical bar the table reaches into the bar's empty edge, so its scroll indicator
            // sits in that gutter rather than over the text.
            .padding(.leading, -rowInsets.bleedLeading)
            .padding(.trailing, -rowInsets.bleedTrailing)
            .modifier(TranscriptViewportProbe(chatId: chatId))
            .background(Theme.sessionPage(lifted: liftedPlane))
            .sheet(item: $reauthRequest) { request in
                AgentReauthenticationSheet(
                    provider: request.provider, hostName: request.hostName, relay: request.relay,
                    onSignedIn: { ReauthOutcomes.shared.resolve(request.key) },
                    resume: canResume ? { resume(request.key, provider: request.provider) } : nil)
            }
    }

    /// Reconnect rows from earlier in the conversation: a user message came after them, so the
    /// chat has moved on (that is also how a sent Resume stops being offered).
    static func earlierReauthRows(_ rows: [TranscriptRow],
                                  sessionReauth: AgentReauthProvider? = nil) -> Set<String> {
        var earlier: Set<String> = []
        var userSince = false
        for row in rows.reversed() {
            switch row.kind {
            case .user:
                userSince = true
            case .errorChip(let message, let reauth, let errorClass) where userSince:
                if reauth != nil || errorClass != nil
                    || (sessionReauth != nil && RunErrors.providerProblem(message) == .signedOut) {
                    earlier.insert(row.id)
                }
            default:
                break
            }
        }
        return earlier
    }

    /// The class card an error row shows, if any: a typed sign-in route keeps its reconnect card
    /// even when the part also carries a class, as on the desktop (`view_transcript.errorPart`).
    static func classCard(reauth: AgentReauthProvider?, errorClass: RunErrorClass?) -> RunErrorClass? {
        reauth == nil ? errorClass : nil
    }

    /// The chat's own agent and model are stored, and no turn is running: resuming never falls
    /// back to a default model.
    /// While the chat's host has remote control off (#379) Resume isn't offered: the composer's
    /// notice says why.
    private var canResume: Bool { chat?.config?.model != nil && !runLive && store.remoteControlGate.maySubmit }

    /// Resume conversation: a new turn in this chat with its own agent and model, from its
    /// existing session. The failed prompt and finished tools are not replayed, and the composer's
    /// draft and attachments are untouched.
    private func resume(_ key: String, provider: AgentReauthProvider = .chatGPTNew) -> Bool {
        guard let chat, chat.config?.model != nil, !runLive else { return false }
        return ReauthOutcomes.shared.resume(key) {
            store.sendRun(prompt: ReauthCopy.resumePrompt(for: provider), chat: chat)
        }
    }

    /// Retry under a typed run error: a new turn in this chat with its own agent and model, sending
    /// the class's prompt. The failed prompt and its tools are not replayed, and the composer is
    /// untouched. The desktop does the same (app_run_retry.zig).
    private func retry(_ rowID: String, _ errorClass: RunErrorClass) {
        guard let chat, canResume, !retriedRows.contains(rowID) else { return }
        // A send the chat refused (its host's remote control is off, #379) leaves Retry offered.
        guard store.sendRun(prompt: errorClass.retryPrompt, chat: chat) else { return }
        retriedRows.insert(rowID)
    }

    @ViewBuilder
    private func reauthCard(_ reauth: AgentReauthProvider, problem: ProviderProblem?,
                            message: String, row: TranscriptRow, earlier: Bool) -> some View {
        let key = ReauthOutcomes.key(chatId: chatId, rowId: row.id)
        let outcomes = ReauthOutcomes.shared
        if outcomes.resolved.contains(key) {
            RecoveryCard(heading: "\(reauth.providerDisplayName) reconnected on \(hostName)",
                         mark: .reconnected, copyText: message) {
                if !earlier, !outcomes.resumed.contains(key), canResume {
                    Button("Resume conversation") { _ = resume(key, provider: reauth) }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .accessibilityIdentifier("agent-reauth-resume")
                }
            }
        } else {
            ErrorChipView(message: message, problem: problem, hostName: hostName,
                          allowNotice: false, provider: reauth, signIn: earlier ? nil : {
                reauthRequest = AgentReauthRequest(provider: reauth, hostName: hostName,
                                                  relay: store.hostRelayClient(), key: key)
            })
        }
    }

    @ViewBuilder
    private func rowView(_ row: TranscriptRow, earlier: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch row.kind {
            case .user(let text):
                UserBubble(text: text, pending: row.timestamp == nil,
                           deviceId: store.hostDeviceId ?? "",
                           expanded: store.expandedUserMessages.contains(row.entryId),
                           onToggle: {
                    // Expanding a prompt is an explicit reading action.
                    // Keep its visible position instead of chasing the tail.
                    scroll.pinned = false
                    if !store.expandedUserMessages.insert(row.entryId).inserted {
                        store.expandedUserMessages.remove(row.entryId)
                    }
                    scroll.refreshLayout?()
                }, onExpansionHeightChanged: { height in
                    guard (userExpansionHeights[row.entryId] ?? 0) != height else { return }
                    userExpansionHeights[row.entryId] = height
                    scroll.refreshLayout?()
                })
            case .generatedImage(let owner, let reference):
                GeneratedImageView(owner: owner, host: store.hostDeviceId ?? "", reference: reference,
                                   siblings: {
                    // Resolve only on tap so an image row does no transcript scan while scrolling.
                    guard let entry = store.entries.first(where: { $0.id == row.entryId && $0.deviceId == owner })
                    else { return nil }
                    return AttachmentPreview.generatedGroup(entryID: entry.id, rowID: row.id,
                                                            images: entry.parts.compactMap {
                        if case .image(let id, let picture) = $0 { return (id, picture) }
                        return nil
                    })
                }, onResize: { scroll.refreshLayout?() })
            case .visual(let title, let script):
                VisualCardView(partKey: row.id, title: title, script: script, cache: visualCache)
            case .artifact(let artifactId, let title, let format, let visibility, let url):
                ArtifactCardView(artifact: ArtifactPresentation(artifactId: artifactId, title: title,
                                                              format: format, visibility: visibility, url: url),
                                 onOpen: {
                    onOpenArtifact(ArtifactPresentation(artifactId: artifactId, title: title,
                                                        format: format, visibility: visibility, url: url))
                })
            case .markdown(let block, let streaming):
                MarkdownRowView(row: row, block: block, streaming: streaming, veils: veils)
            case .toolGroup(let tools, let autoOpen):
                HostedToolGroup(id: row.id, tools: tools, autoOpen: autoOpen,
                                folds: folds, onResize: { scroll.refreshLayout?() })
            case .inputChip(let header, let resolved, let requestId, let proposal):
                QuestionChipRow(store: store, requestId: requestId, header: header, resolved: resolved,
                                proposal: proposal,
                                host: (store.hostDeviceId ?? chat?.deviceId).flatMap(deviceName) ?? "",
                                deviceName: deviceName)
            case .errorChip(let message, let reauth, let errorClass)
                where Self.classCard(reauth: reauth, errorClass: errorClass) != nil:
                let shown = Self.classCard(reauth: reauth, errorClass: errorClass)!
                RunErrorClassCard(errorClass: shown, detail: message,
                                  canRetry: canResume && !earlier && !retriedRows.contains(row.id),
                                  onRetry: { retry(row.id, shown) })
            case .errorChip(let message, let reauth, _):
                // A host-typed failure keeps its reconnect controls. Plain signed-out errors also offer
                // inline re-authentication when the chat's own stored harness supports host OAuth login.
                let problem = reauth == nil ? RunErrors.providerProblem(message) : nil
                let inferredReauth = (reauth == nil && problem == .signedOut)
                    ? AgentReauthProvider.forSignedOutSession(harness: chat?.config?.harness, model: chat?.config?.model)
                    : nil
                if let provider = reauth ?? inferredReauth {
                    reauthCard(provider, problem: problem, message: message, row: row, earlier: earlier)
                } else {
                    ErrorChipView(message: message, problem: problem, hostName: hostName)
                }
            }
            if let timestamp = row.timestamp {
                MessageFooterView(timestamp: timestamp, copyText: row.copyText,
                                  entryID: row.entryId, trailing: {
                    if case .user = row.kind { return true }
                    return false
                }())
            }
        }
        .padding(.top, row.topGap)
        .padding(.leading, rowInsets.leading)
        .padding(.trailing, rowInsets.trailing)
        .frame(maxWidth: Self.maxContentWidth)
        .frame(maxWidth: .infinity)
    }
}

private struct AgentReauthRequest: Identifiable {
    let id = UUID()
    let provider: AgentReauthProvider
    let hostName: String
    let relay: DeviceRelayClient?
    /// The row that opened the sheet (`ReauthOutcomes.key`).
    let key: String
}

struct TranscriptGeometry: Equatable {
    var contentHeight: CGFloat
    var viewportHeight: CGFloat
    var offset: CGFloat
    var bottom: CGFloat
}

@Observable
final class ScrollState {
    var pinned = true
    var showJump = false
    /// Tail window: initially only the newest `rowLimit` rows reach the table.
    /// While reading, retain its leading identity as new rows arrive rather
    /// than evicting history under the reader. Scrolling near the top grows
    /// it by `rowLimitStep`; jumping back to the bottom resets it.
    static let defaultRowLimit = 200
    static let rowLimitStep = 200
    var rowLimit = defaultRowLimit
    @ObservationIgnored weak var nativeScrollView: UIScrollView?
    @ObservationIgnored var refreshLayout: (() -> Void)?
    @ObservationIgnored var jumpToLatest: ((Bool) -> Void)?
    @ObservationIgnored var interactionEpoch: UInt64 = 0
    @ObservationIgnored var userScrolling = false
    @ObservationIgnored var userDragging = false
    @ObservationIgnored var distanceFromBottom: CGFloat = 0
    @ObservationIgnored private var movingTowardBottom = false
    @ObservationIgnored private var windowStartID: String?
    @ObservationIgnored private var windowRowCount = 0

    /// UIKit supplies finger motion separately: self-sizing rows and native
    /// rubber-band recovery can change the offset without any user intent.
    /// Geometry-only callers may infer direction only in a stable layout,
    /// and only within the content range (never from elastic overscroll).
    func observe(old: TranscriptGeometry, new: TranscriptGeometry, dragDelta: CGFloat? = nil) {
        distanceFromBottom = new.bottom
        let delta: CGFloat
        if let dragDelta {
            delta = dragDelta
        } else if old.contentHeight == new.contentHeight, old.viewportHeight == new.viewportHeight {
            let end = max(0, new.contentHeight - new.viewportHeight)
            delta = min(max(0, new.offset), end) - min(max(0, old.offset), end)
        } else {
            delta = 0
        }
        if userDragging, delta < -0.5 {
            pinned = false
            movingTowardBottom = false
        }
        if userDragging, delta > 0.5 {
            movingTowardBottom = true
            if new.bottom <= TranscriptView.stickThreshold { pinned = true }
        }
        let show = !pinned && new.bottom > TranscriptView.jumpThreshold
        if showJump != show { showJump = show }
    }

    func beginGesture() {
        userScrolling = true
        userDragging = true
        movingTowardBottom = false
    }

    func endGesture() {
        if userScrolling, movingTowardBottom,
           distanceFromBottom <= TranscriptView.stickThreshold { pinned = true }
        userScrolling = false
        userDragging = false
        movingTowardBottom = false
        showJump = !pinned && distanceFromBottom > TranscriptView.jumpThreshold
    }

    func arm() {
        pinned = true
        showJump = false
        movingTowardBottom = false
    }

    /// Older rows stay unbuilt until requested. A released reader owns the
    /// current window's leading edge: appending a block (for example, the
    /// paragraph after a closing code fence) must not delete a row at its
    /// head and reindex every realized history cell. Grow only at the tail
    /// until follow resumes, or toward the head when rowLimit grows.
    func tailWindow(_ rows: [TranscriptRow]) -> [TranscriptRow] {
        var start = max(0, rows.count - rowLimit)
        if !pinned, let windowStartID,
           let retained = rows.firstIndex(where: { $0.id == windowStartID }) {
            start = min(start, retained)
        }
        // This is rendering bookkeeping, not observable view state. Retain
        // an identity rather than an index so hydration/prepends cannot
        // silently slide the reader's window either.
        windowStartID = rows.isEmpty ? nil : rows[start].id
        windowRowCount = rows.count - start
        return start == 0 ? rows : Array(rows[start...])
    }

    /// Grow the window toward `total` rows; never below the default, never
    /// above the transcript's actual row count.
    func growRowLimit(total: Int) {
        // Appends may have grown a reader's window past rowLimit already.
        // Grow from its actual size so reaching the top always reveals older
        // history instead of spending a step catching up with the live tail.
        let current = pinned ? rowLimit : max(rowLimit, windowRowCount)
        rowLimit = max(Self.defaultRowLimit, min(total, current + Self.rowLimitStep))
    }

    /// Grow the window just enough that transcript row `index` is inside it.
    func revealRow(atTranscriptIndex index: Int, total: Int) {
        guard index >= 0 else { return }
        rowLimit = max(Self.defaultRowLimit, min(total, max(rowLimit, index + 1)))
    }

    func resetRowLimit() {
        rowLimit = Self.defaultRowLimit
        windowStartID = nil
        windowRowCount = 0
    }
}

/// Row-build cache: one incremental parser per streaming part plus a memo of
/// settled parses. Owned by the SessionStore (NOT view @State) so the parses
/// survive across view instances — re-opening a chat re-parses nothing.
@MainActor
final class TranscriptBuilderCache {
    private var parsers: [String: IncrementalMarkdownParser] = [:]
    private var completed: [String: CompletedParse] = [:]
    /// Per-entry row memo: on a doc update only the entries the update
    /// touched (a new decode `stamp`) re-walk their parts; every other entry
    /// contributes its rows verbatim.
    private var entryRows: [String: TranscriptRowBuilder.EntryRowCache] = [:]
    private var cachedRevision: UInt64?
    private var cachedRows: [TranscriptRow] = []
    private var prewarming = false

    /// Rows for the store's current `revision`. Rows only change when the doc
    /// does — gate on the revision and hand back the same array.
    func rows(revision: UInt64,
              entries: [MessageEntry],
              pendingSends: [PendingSend]) -> [TranscriptRow] {
        if cachedRevision == revision { return cachedRows }
        cachedRows = Perf.measure(PerfSpan.transcriptRows) {
            TranscriptRowBuilder.rows(entries: entries, pendingSends: pendingSends,
                                      parsers: &parsers, completed: &completed,
                                      entryRows: &entryRows)
        }
        cachedRevision = revision
        return cachedRows
    }

    /// Parse every settled part OFF the main thread and merge into the memo,
    /// so the first `rows()` of a freshly hydrated long session assembles from
    /// memo hits instead of parsing the whole transcript inside body — that
    /// synchronous parse was the "empty transcript for a while" on open.
    func prewarm(entries: [MessageEntry]) {
        guard !prewarming else { return }
        var jobs: [(key: String, text: String)] = []
        for entry in entries where entry.role != .user {
            let streaming = entry.status == .streaming
            let lastIx = entry.parts.indices.last
            for (ix, part) in entry.parts.enumerated() {
                guard case .text(let partId, let text) = part, !text.isEmpty else { continue }
                if streaming && ix == lastIx { continue }  // live tail: incremental parser's job
                let key = "\(entry.id)#\(partId)"
                if completed[key]?.source != text {
                    jobs.append((key, text))
                }
            }
        }
        guard !jobs.isEmpty else { return }
        prewarming = true
        Task { @MainActor [weak self] in
            let parsed = await Task.detached(priority: .userInitiated) {
                jobs.map { (key: $0.key, text: $0.text, blocks: MarkdownParser.parse($0.text)) }
            }.value
            guard let self else { return }
            self.prewarming = false
            for job in parsed where self.completed[job.key]?.source != job.text {
                self.completed[job.key] = CompletedParse(source: job.text, blocks: job.blocks)
            }
        }
    }
}

/// Keep each row's fade clock across hosted-cell reconfiguration. A replaced
/// hosting view disappearing must not discard the replacement's active fade.
@Observable
final class VeilStore {
    @ObservationIgnored private var veils: [String: RowVeil] = [:]

    func veil(for rowId: String, seededLength: Int, reduceMotion: Bool) -> RowVeil? {
        if reduceMotion {
            // On re-enable, seed from everything already displayed at full opacity.
            veils.removeValue(forKey: rowId)
            return nil
        }
        return veil(for: rowId, seededLength: seededLength)
    }

    func veil(for rowId: String, seededLength: Int) -> RowVeil {
        if let existing = veils[rowId] {
            // Register the delta before Text is constructed. Doing this in
            // onChange paints one opaque frame, then makes the same words dark.
            existing.noteLength(seededLength)
            return existing
        }
        let veil = RowVeil(seededLength: seededLength)
        veils[rowId] = veil
        return veil
    }
}

// MARK: - User bubble (transcript.rs:1671)

struct UserBubble: View {
    let text: String
    var pending = false
    /// The chat's host device — where attachment files live (read-back key).
    var deviceId = ""
    var expanded = false
    var onToggle: () -> Void = {}
    var onExpansionHeightChanged: (CGFloat) -> Void = { _ in }
    @State private var fullHeight: CGFloat = 0
    @State private var collapsedHeight: CGFloat = 0

    static func needsCollapse(_ text: String) -> Bool {
        text.count > 400 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 5
    }

    private func prompt(_ text: String) -> some View {
        Text(text)
            .font(Theme.sans(MD.textSize))
            .lineSpacing(MD.lineHeight - MD.textSize - 4)
            .foregroundStyle(Theme.text)
    }

    var body: some View {
        // Attachment refs ride the message text (message-attachments.ts
        // transport); split them out and render thumbnails above the bubble,
        // exactly like the desktop's user rows.
        let parsed = parseUserMessage(text)
        VStack(alignment: .trailing, spacing: 8) {
            if !parsed.images.isEmpty, !deviceId.isEmpty {
                UserAttachmentsStrip(deviceId: deviceId, attachments: parsed.images)
            }
            if !parsed.files.isEmpty {
                UserFileAttachmentsList(files: parsed.files)
            }
            if !parsed.text.isEmpty {
                let collapsible = Self.needsCollapse(parsed.text) || fullHeight > collapsedHeight + 0.5
                VStack(alignment: .leading, spacing: 0) {
                    prompt(parsed.text)
                        .lineLimit(expanded ? nil : 5)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if !expanded { collapsedHeight = height }
                        }
                        .background(alignment: .topLeading) {
                            if expanded {
                                prompt(parsed.text)
                                    .lineLimit(5)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .hidden()
                                    .accessibilityHidden(true)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { collapsedHeight = $0 }
                            }
                        }
                        .background(alignment: .topLeading) {
                            prompt(parsed.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .hidden()
                                .accessibilityHidden(true)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        }
                    if collapsible {
                        Button {
                            onToggle()
                        } label: {
                            Text(expanded ? "Show less" : "Show more")
                                .font(Theme.sans(14))
                                .foregroundStyle(Theme.textMuted)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    }
                }
                .onChange(of: expanded && collapsedHeight > 0 ? max(0, fullHeight - collapsedHeight) : 0, initial: true) { _, height in
                    onExpansionHeightChanged(height)
                }
                    .padding(.horizontal, Theme.spaceLG)
                    .padding(.vertical, Theme.spaceMD)
                    .background(
                        Theme.surfaceRaised.mix(with: Theme.accent, by: 0.06, in: .device),
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: Theme.bubbleRadius,
                            bottomLeadingRadius: Theme.bubbleRadius,
                            bottomTrailingRadius: 6,
                            topTrailingRadius: Theme.bubbleRadius,
                            style: .continuous
                        )
                    )
                    .frame(maxWidth: TranscriptView.maxContentWidth * 0.8, alignment: .trailing)
                    // Keep the speaker visible even when a prompt fills a phone's width.
                    .padding(.leading, Theme.gutter)
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = parsed.text
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                    }
            }
        }
        .opacity(pending ? 0.65 : 1)
        .frame(maxWidth: .infinity, alignment: .trailing)
        // Jump-button visibility can animate the enclosing transcript update.
        // Do not let that tween sweep the disclosure through revealed text.
        .transaction { $0.animation = nil }
    }
}

// MARK: - Markdown row with veil

struct MarkdownRowView: View {
    let row: TranscriptRow
    let block: MDBlock
    let streaming: Bool
    let veils: VeilStore

    @State private var fading = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var textLength: Int {
        switch block {
        case .paragraph(let runs), .heading(_, let runs): return runs.reduce(0) { $0 + $1.text.count }
        default: return 0
        }
    }

    var body: some View {
        // Keep the same native text view through the streaming → settled
        // handoff so finishing a response doesn't throw away its selection.
        let length = textLength
        let veil = streaming && isVeilable
            ? veils.veil(for: row.id, seededLength: length, reduceMotion: reduceMotion) : nil
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: veil == nil || !fading)) { _ in
            MarkdownBlockView(block: block, cacheKey: row.id, veil: veil)
        }
        .task(id: veil == nil ? nil : length) {
            guard veil?.isFading == true else {
                fading = false
                return
            }
            fading = true
            // Another append cancels this deadline. Do not keep requesting
            // frames through a pause in the reply.
            try? await Task.sleep(for: .milliseconds(RowVeil.fadeMs))
            guard !Task.isCancelled else { return }
            fading = false
        }
        .transaction { $0.animation = nil }
    }

    private var isVeilable: Bool {
        switch block {
        case .paragraph, .heading: return true
        default: return false
        }
    }
}

// MARK: - Tool group (transcript.rs render_tool_group)

/// Read fold state inside the hosting view, so a toggle preserves that view's
/// animation and identity instead of reconfiguring every visible table cell.
@Observable
final class ToolGroupFolds {
    var values: [String: Bool] = [:]
    /// Groups the user expanded past the visible cap ("Show N earlier"),
    /// keyed by group row id.
    var revealed: Set<String> = []
}

/// An open group with more than `cap` tools renders only the tail plus a
/// "Show N earlier" affordance — a 30-minute turn can produce groups of
/// hundreds, and every chip is a hosted view inside one self-sizing cell.
func toolGroupTail(_ tools: [ToolItem], revealAll: Bool,
                   cap: Int = 20) -> (visible: ArraySlice<ToolItem>, hidden: Int) {
    guard !revealAll, tools.count > cap else { return (tools[...], 0) }
    return (tools.suffix(cap), tools.count - cap)
}

private struct HostedToolGroup: View {
    let id: String
    let tools: [ToolItem]
    let autoOpen: Bool
    let folds: ToolGroupFolds
    let onResize: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let open = folds.values[id] ?? autoOpen
        let window = toolGroupTail(tools, revealAll: folds.revealed.contains(id))
        ToolGroupView(tools: tools, open: open, userToggled: folds.values[id] != nil,
            hiddenEarlier: window.hidden,
            onShowEarlier: {
                folds.revealed.insert(id)
                onResize()
            },
            toggle: {
                withAnimation(reduceMotion ? nil : Motion.resize) { folds.values[id] = !open }
            }, onDetailChanged: onResize)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in onResize() }
    }
}

/// Interpolate actual layout height, not just the painted position of children.
/// The native table can then keep following and reading anchors on every frame.
private struct ToolRevealLayout: Layout, Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: size.height * min(1, max(0, progress)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                             proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

struct ToolGroupView: View {
    let tools: [ToolItem]
    let open: Bool
    let userToggled: Bool
    /// Tools older than the visible cap, hidden behind "Show N earlier".
    var hiddenEarlier: Int = 0
    var onShowEarlier: () -> Void = {}
    let toggle: () -> Void
    var onDetailChanged: () -> Void = {}
    @State private var retainingDetails = false
    @Environment(\.duoChat) private var duoChat
    @Environment(\.inspectDiff) private var inspectDiff

    /// The tools actually rendered — the tail after the hidden prefix.
    private var visibleTools: ArraySlice<ToolItem> {
        tools.suffix(tools.count - min(hiddenEarlier, tools.count))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                Group {
                    if duoChat {
                        // A Duo reads the group as one line of chips (DuoChat).
                        ToolChipStrip(tools: tools, open: open)
                    } else {
                        HStack(spacing: 10) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .rotationEffect(.degrees(open ? 90 : 0))
                                .frame(width: 22)
                            Text(toolGroupSummary(tools))
                                .font(Theme.sans(Theme.previewSize, weight: .medium))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Theme.spaceMD)
                        .padding(.vertical, Theme.spaceSM)
                        .frame(minHeight: Theme.hitTarget)
                        .background(ink(0.045), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .foregroundStyle(Theme.textMuted)
                .frame(minHeight: 44)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(PressWashButtonStyle(cornerRadius: 16))
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows or hides tool activity")

            if duoChat, let summary = DiffSummary.from(tools) {
                DiffSummaryCard(summary: summary, onTap: inspectDiff.map { inspect -> () -> Void in { inspect(summary) } })
                    .padding(.bottom, 6)
            }

            ToolRevealLayout(progress: open ? 1 : 0) {
                if open || retainingDetails {
                    VStack(alignment: .leading, spacing: 0) {
                        if hiddenEarlier > 0 {
                            Button(action: onShowEarlier) {
                                Text("Show \(hiddenEarlier) earlier")
                                    .font(Theme.sans(13))
                                    .foregroundStyle(Theme.textMuted)
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("show-earlier-tools")
                        }
                        let shown = Array(visibleTools.enumerated())
                        ForEach(shown, id: \.offset) { index, tool in
                            ToolChipRow(tool: tool, continues: index < shown.count - 1, onResize: onDetailChanged)
                        }
                    }
                }
            }
            .clipped()
            .allowsHitTesting(open)
            .accessibilityHidden(!open)
            .task(id: open) {
                if open { retainingDetails = true }
                else {
                    try? await Task.sleep(for: .milliseconds(250))
                    if !Task.isCancelled { retainingDetails = false }
                }
            }
        }
    }
}

/// Desktop activity rail: quiet summary, connected icons, plain detail rows.
/// Long commands remain available through a disclosure instead of being lost
/// to middle truncation on a phone.
struct ToolChipRow: View {
    let tool: ToolItem
    var continues = false
    var onResize: () -> Void = {}
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.inspectTool) private var inspectTool

    var body: some View {
        Button {
            // Lying flat on a Duo, the row opens in the Inspect pane beside the chat.
            if let inspectTool, !tool.call.isThought { inspectTool(tool); return }
            withAnimation(reduceMotion ? nil : Motion.resize) { expanded.toggle() }
            onResize()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 5) {
                    Rectangle().fill(Theme.borderStrong).frame(width: 1, height: 5)
                    Image(systemName: tool.call.chipSymbol)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textMuted)
                        .frame(width: 26, height: 18)
                    Rectangle().fill(continues ? Theme.borderStrong : .clear)
                        .frame(width: 1)
                }
                .frame(width: 26)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(tool.call.chipLabel)
                            .font(Theme.sans(14, weight: .medium))
                            .foregroundStyle(Theme.textMuted)
                        // One status word, coloured only for a failure (DESIGN.md quiet list, rule 4):
                        // a blocked call and a search that found nothing are not failures.
                        if tool.outcome != .ok {
                            Text(tool.outcome.statusWord).font(Theme.sans(12))
                                .foregroundStyle(tool.outcome.isDanger ? Theme.danger : Theme.textFaint)
                        } else if !tool.resolved {
                            Text(tool.call.isThought ? "Thinking" : "Running")
                                .font(Theme.sans(12)).foregroundStyle(Theme.textFaint)
                        }
                    }
                    if tool.call.isThought {
                        ThoughtDetail(text: tool.call.chipDetail, live: !tool.resolved, expanded: expanded)
                    } else if !tool.call.chipDetail.isEmpty {
                        Text(expanded ? tool.call.expandedDetail : tool.call.chipDetail)
                            .font(Theme.mono(13))
                            .foregroundStyle(Theme.text.opacity(0.85))
                            .lineLimit(expanded ? nil : 2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityHint(tool.call.isThought ? "Shows the full thought" : "Shows the full tool details")
        .contextMenu {
            Button("Copy details", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = tool.call.expandedDetail
            }
        }
    }
}

/// A thought's body: prose in the reply's typeface, so it scales with
/// Dynamic Type like the reply does. Collapsed, it previews two lines, the
/// newest while the model is still thinking.
private struct ThoughtDetail: View {
    let text: String
    let live: Bool
    let expanded: Bool

    var body: some View {
        if !text.isEmpty {
            Text(Self.inlineMarkdown(expanded ? text : thoughtPreview(text, live: live)))
                .font(Theme.sans(14))
                .foregroundStyle(Theme.text.opacity(0.85))
                .lineLimit(expanded ? nil : 2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// MARK: - Chips (transcript.rs ErrorChip / InputChip)

/// Like Nano's notice, keep the explanation and its actions together. The
/// illustration only shares the heading's line so a narrow phone pane can
/// still use the whole card for the diagnostic and larger Dynamic Type.
private enum RecoveryMark: View {
    case connection, key, restart, limit, warning, reconnected

    var body: some View {
        switch self {
        case .connection: illustration("recovery-connection", width: 56)
        case .key: illustration("recovery-key", width: 44)
        case .restart: illustration("recovery-restart", width: 44)
        case .limit: symbol("clock", tone: Theme.danger)
        case .warning: symbol("exclamationmark.triangle", tone: Theme.danger)
        case .reconnected: symbol("checkmark.circle", tone: Theme.statusCompleted)
        }
    }

    private func illustration(_ name: String, width: CGFloat) -> some View {
        PaperIllustration(name: name)
            .frame(width: width, height: 44)
    }

    private func symbol(_ name: String, tone: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .medium))
            .frame(width: 30, height: 30)
            .tintedChip(tone, in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct RecoveryCard<Content: View>: View {
    let heading: String
    let mark: RecoveryMark
    let copyText: String
    @ViewBuilder let content: Content
    @State private var copied = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                mark.accessibilityHidden(true)
                Text(heading)
                    .font(Theme.sans(15, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("error-chip-label")
                if !copyText.isEmpty {
                    Button {
                        UIPasteboard.general.string = copyText
                        copied = true
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        Image(systemName: copied ? "checkmark" : "square.on.square")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.textMuted)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(copied ? "Copied" : "Copy diagnostic")
                    .accessibilityIdentifier("error-chip-copy")
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        copied = false
                    }
                }
            }
            content
        }
        .font(Theme.sans(14, relativeTo: .subheadline))
        .foregroundStyle(Theme.text)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surfaceRaised.opacity(0.65), in: shape)
        .overlay { shape.strokeBorder(Theme.border, lineWidth: 1).allowsHitTesting(false) }
    }
}

struct ErrorChipView: View {
    let message: String
    var problem: ProviderProblem? = nil
    var hostName = "the execution device"
    var allowNotice = true
    var provider: AgentReauthProvider? = nil
    var signIn: (() -> Void)? = nil

    var notice: RestartNotice? { allowNotice && problem == nil ? RunErrors.restartNotice(message) : nil }
    var isNotice: Bool { notice != nil }

    private var presentation: (label: String, mark: RecoveryMark) {
        if let notice { return (notice.label, .restart) }
        if let problem { return (problem.label, problem == .limitReached ? .limit : .key) }
        if let provider { return ("\(provider.providerDisplayName) sign-in required", .key) }
        if allowNotice, RunErrors.connectionClosed(message) { return ("Connection closed", .connection) }
        return ("Error", .warning)
    }

    var label: String { presentation.label }

    var body: some View {
        let shown = presentation
        RecoveryCard(heading: shown.label, mark: shown.mark, copyText: message) {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let problem {
                Text(problem.hint(hostName: hostName))
                    .font(Theme.sans(13, relativeTo: .footnote))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("error-chip-hint")
            }
            if let signIn, let provider {
                Button(action: signIn) {
                    if problem == .signedOut {
                        Label("Re-authenticate", systemImage: "arrow.triangle.2.circlepath")
                    } else {
                        Text(provider == .chatGPTNew ? "Continue with ChatGPT" : "Reconnect ChatGPT")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("agent-reauth-sign-in")
            }
        }
    }
}

/// The class and its remedy come from the host. Copy includes the summary
/// and the original diagnostic even when Details is folded.
struct RunErrorClassCard: View {
    let errorClass: RunErrorClass
    let detail: String
    var canRetry = false
    var onRetry: () -> Void = {}
    @State private var showsDetail = false

    var body: some View {
        RecoveryCard(heading: errorClass.label, mark: .connection,
                     copyText: "\(errorClass.summary)\n\n\(detail)") {
            Text(errorClass.summary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }
                VStack(alignment: .leading, spacing: 4) { actions }
            }
            if showsDetail {
                Text(detail)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("run-error-detail")
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if canRetry {
            Button(errorClass.actionLabel, action: onRetry)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("run-error-retry")
        }
        Button {
            showsDetail.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(errorClass.detailsLabel)
                Image(systemName: showsDetail ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(Theme.textMuted)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsDetail ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("run-error-details")
    }
}

/// A question's chip, with what the ledger says about who answered it; an MCP server proposal the
/// host decided is its read-only card instead (McpProposalPhone).
struct QuestionChipRow: View {
    let store: SessionStore
    let requestId: String
    let header: String
    let resolved: Bool
    let proposal: Bool
    /// The computer the chat runs on; empty when the phone doesn't know it.
    let host: String
    let deviceName: (String) -> String?

    var body: some View {
        if proposal, let state = McpProposalPhone.card(for: requestId, in: store.entries, host: host) {
            if resolved {
                McpProposalCard(state: state, title: header.isEmpty ? McpProposalPhone.header : header,
                                inTranscript: true)
            } else {
                // Open: the card stands in the panel's place; the chip says who decides.
                InputChipView(header: header, resolved: false, status: state.status)
            }
        } else {
            InputChipView(header: header, resolved: resolved, status: QuestionOutcomes.chipStatus(
                requestId: requestId, resolved: resolved, commands: store.questionCommands,
                deviceId: store.deviceId,
                deviceName: { id in
                    deviceName(id) ?? (id == store.hostDeviceId && !host.isEmpty ? host : nil)
                }))
        }
    }
}

struct InputChipView: View {
    let header: String
    let resolved: Bool
    /// What the chip says about the question: who answered, or that it closed
    /// (QuestionOutcomes.chipStatus). Open, it replaces "Awaiting your answer…".
    var status: String? = nil

    var body: some View {
        // Neutral throughout — resolution never recolors.
        HStack(spacing: 8) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textMuted)
                .frame(width: 20, height: 20)
                .background(ink(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text("Question")
                .font(Theme.sans(12, weight: .medium))
                .foregroundStyle(Theme.text)
            Text(resolved ? header : (status ?? "Awaiting your answer…"))
                .font(Theme.sans(12))
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
            Spacer(minLength: 0)
            if resolved, let status, !status.isEmpty {
                Text(status)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.textFaint)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 38)
        .background(ink(0.045), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
