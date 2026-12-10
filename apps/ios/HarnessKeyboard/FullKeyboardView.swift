// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Root UIKit keyboard surface coordinating the Liquid Glass backdrop, top suggestion/Hex
/// strip, animated recording bar, tactile key plane, swipe typing, haptics, and clicks.
@MainActor
final class FullKeyboardView: UIView, KeyboardKeyPlaneDelegate {
    var model = FullKeyboardModel() {
        didSet {
            if model != oldValue {
                refreshLayoutAndPlane()
            }
        }
    }

    var hasFullAccess: Bool = false {
        didSet {
            if hasFullAccess != oldValue {
                refreshDictationUI()
            }
        }
    }

    var needsInputModeSwitchKey: Bool = true {
        didSet {
            if needsInputModeSwitchKey != oldValue {
                setNeedsLayout()
            }
        }
    }

    var returnKeyType: UIReturnKeyType = .default {
        didSet {
            if returnKeyType != oldValue {
                refreshLayoutAndPlane()
            }
        }
    }

    /// Real `UIButton` wired directly to `UIInputViewController.handleInputModeList(from:with:)`
    /// so iOS presents the native globe keyboard switcher menu on long press.
    let globeButton: UIButton = {
        let btn = UIButton(type: .custom)
        btn.backgroundColor = .clear
        btn.accessibilityLabel = "Next keyboard"
        return btn
    }()

    var onInsertText: ((String) -> Void)?
    var onDeleteBackward: (() -> Void)?
    var onSpace: (() -> Void)?
    var onReturn: (() -> Void)?
    var onRequestNextKeyboard: (() -> Void)?
    var onModelChanged: ((FullKeyboardModel) -> Void)?

    private let dictation: KeyboardLocalDictation
    private let textProxyProvider: () -> (any KeyboardTextEditingTarget)
    private let keyTickDriver = CoreHapticsKeyTickDriver()
    private let trackpadHaptics = TrackpadHapticFeedback()
    private let textChecker = UITextChecker()

    private let backdropView = KeyboardBackdropView()
    private let stripView = KeyboardStripView()
    private let recordingStripView = KeyboardRecordingStripView()
    private let keyPlaneView = KeyboardKeyPlaneView()

    private var palette: FullKeyboardPalette
    private var lastSwipedCandidates: [SwipeDecoder.Candidate] = []
    private var lastSwipedInsertedText: String?
    private var activeSwipePreview: String?
    private var lastContextPrefix: String = ""

    init(
        initialModel: FullKeyboardModel,
        dictation: KeyboardLocalDictation,
        textTargetProvider: @escaping () -> (any KeyboardTextEditingTarget)
    ) {
        self.model = initialModel
        self.dictation = dictation
        self.textProxyProvider = textTargetProvider
        self.palette = FullKeyboardPalette(isDark: FullKeyboardPalette.isDark(traits: UITraitCollection.current))

        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = false

        addSubview(backdropView)
        addSubview(stripView)
        addSubview(recordingStripView)
        addSubview(keyPlaneView)
        addSubview(globeButton)

        recordingStripView.isHidden = true
        recordingStripView.alpha = 0

        keyPlaneView.delegate = self

        wireCallbacks()
        applyPalette(FullKeyboardPalette(isDark: FullKeyboardPalette.isDark(traits: traitCollection)))

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: FullKeyboardView, _) in
            let next = FullKeyboardPalette(isDark: FullKeyboardPalette.isDark(traits: view.traitCollection))
            view.applyPalette(next)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func prepareHaptics() {
        guard hasFullAccess, dictation.settings.hapticStrength != .off else { return }
        keyTickDriver.prepare()
    }

    func tearDownHaptics() {
        keyTickDriver.tearDown()
        trackpadHaptics.tearDown()
    }

    func textContextDidChange() {
        let before = textProxyProvider().documentContextBeforeInput ?? ""
        if before != lastContextPrefix {
            lastContextPrefix = before
        }
        refreshSuggestions()
    }

    func refreshDictationUI() {
        let isRecordingPhase = dictation.phase.isActive
        let wasHidden = recordingStripView.isHidden

        if isRecordingPhase {
            let status: String
            switch dictation.phase {
            case .starting: status = "Starting mic…"
            case .recording(let viaWarm): status = viaWarm ? "Cohere listening…" : "Listening…"
            case .transcribing: status = "Transcribing…"
            case .translating: status = "Translating…"
            case .idle: status = ""
            }
            let isProcessing = (dictation.phase == .transcribing || dictation.phase == .translating)
            let isRecording = (dictation.phase == .recording(viaWarmHost: false) || dictation.phase == .recording(viaWarmHost: true))
            recordingStripView.update(
                statusText: status,
                settledLiveText: dictation.liveSettledText,
                volatileLiveText: dictation.liveVolatileText,
                level: dictation.liveLevel,
                isProcessing: isProcessing,
                isRecording: isRecording
            )
            if wasHidden {
                setRecordingStripVisible(true)
            }
        } else if !wasHidden {
            setRecordingStripVisible(false)
        }

        refreshSuggestions()
        keyPlaneView.refreshKeys()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdropView.frame = bounds
        let isCompact = traitCollection.verticalSizeClass == .compact || bounds.height < 230
        let built = KeyboardPlaneLayout.build(
            size: bounds.size,
            page: model.page,
            needsInputModeSwitchKey: needsInputModeSwitchKey,
            returnKeyType: returnKeyType,
            isCompactHeight: isCompact
        )
        keyPlaneView.layout = built
        keyPlaneView.frame = bounds
        stripView.frame = built.stripFrame
        recordingStripView.frame = built.stripFrame
        if let globeKey = built.key(for: .globe) {
            globeButton.isHidden = false
            globeButton.frame = globeKey.frame
        } else {
            globeButton.isHidden = true
            globeButton.frame = .zero
        }
    }

    // MARK: - Wiring & Palette

    private func wireCallbacks() {
        trackpadHaptics.allowsHaptics = { [weak self] in
            guard let self else { return false }
            return self.hasFullAccess && self.dictation.settings.hapticStrength != .off
        }

        dictation.onStateChanged = { [weak self] in
            self?.refreshDictationUI()
        }

        stripView.onSelectSuggestion = { [weak self] index, chosen in
            self?.handleSuggestionTap(at: index, text: chosen)
        }
        stripView.onTapUndo = { [weak self] in
            self?.performDictationUndo()
        }
        stripView.onTapBanner = { [weak self] in
            self?.dictation.performBannerAction()
        }
        stripView.onDismissBanner = { [weak self] in
            self?.dictation.dismissBanner()
        }
        stripView.onToggleTranslate = { [weak self] in
            guard let self else { return }
            self.playFunctionHaptic()
            self.dictation.toggleTranslate()
            self.keyPlaneView.refreshKeys()
        }
        stripView.onSelectTranslateTarget = { [weak self] code in
            guard let self else { return }
            self.playFunctionHaptic()
            self.dictation.setTranslateTarget(code: code)
            self.keyPlaneView.refreshKeys()
        }
        stripView.onMicTap = { [weak self] in
            guard let self else { return }
            self.playFunctionHaptic()
            self.dictation.handleMicTap(hasFullAccess: self.hasFullAccess)
        }
        stripView.onMicHoldStart = { [weak self] in
            guard let self else { return }
            self.playFunctionHaptic(.medium)
            self.dictation.beginHoldToTalk(hasFullAccess: self.hasFullAccess)
        }
        stripView.onMicHoldEnd = { [weak self] in
            guard let self else { return }
            self.dictation.finishDictation()
        }

        recordingStripView.onCancel = { [weak self] in
            self?.playFunctionHaptic(.light)
            self?.dictation.cancel()
        }
        recordingStripView.onDone = { [weak self] in
            self?.playFunctionHaptic(.medium)
            self?.dictation.finishDictation()
        }
    }

    private func applyPalette(_ next: FullKeyboardPalette) {
        palette = next
        stripView.palette = next
        recordingStripView.palette = next
        keyPlaneView.palette = next
        setNeedsDisplay()
    }

    private func refreshLayoutAndPlane() {
        let isCompact = traitCollection.verticalSizeClass == .compact || bounds.height < 230
        keyPlaneView.layout = KeyboardPlaneLayout.build(
            size: bounds.size,
            page: model.page,
            needsInputModeSwitchKey: needsInputModeSwitchKey,
            returnKeyType: returnKeyType,
            isCompactHeight: isCompact
        )
        keyPlaneView.refreshKeys()
        setNeedsLayout()
    }

    private func setRecordingStripVisible(_ visible: Bool) {
        stripView.dismissLanguagePicker()
        let reduceMotion = UIAccessibility.isReduceMotionEnabled || window == nil
        if visible {
            recordingStripView.isHidden = false
            if reduceMotion {
                recordingStripView.alpha = 1
                stripView.alpha = 0
                stripView.isHidden = true
            } else {
                UIView.animate(springDuration: 0.24, bounce: 0.0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.recordingStripView.alpha = 1
                    self.stripView.alpha = 0
                } completion: { _ in
                    if self.dictation.phase.isActive {
                        self.stripView.isHidden = true
                    }
                }
            }
        } else {
            stripView.isHidden = false
            if reduceMotion {
                stripView.alpha = 1
                recordingStripView.alpha = 0
                recordingStripView.isHidden = true
            } else {
                UIView.animate(springDuration: 0.24, bounce: 0.0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.stripView.alpha = 1
                    self.recordingStripView.alpha = 0
                } completion: { _ in
                    if !self.dictation.phase.isActive {
                        self.recordingStripView.isHidden = true
                    }
                }
            }
        }
    }

    // MARK: - KeyboardKeyPlaneDelegate

    var currentModel: FullKeyboardModel { model }
    var currentReturnKeyType: UIReturnKeyType { returnKeyType }
    var isReturnEnabled: Bool { true }
    var isSwipeEnabled: Bool { dictation.settings.swipeTypingEnabled }

    var spaceBarSubtitle: String {
        if dictation.settings.translateEnabled {
            let target = TranslationTarget.find(code: dictation.settings.translateTargetCode)
            return "CodeGraff · \(target.shortCode)"
        }
        return "CodeGraff"
    }

    var textTarget: any KeyboardTextEditingTarget { textProxyProvider() }

    func keyPlaneDidPressKeyDown(_ kind: KeyboardKeyKind) {
        if hasFullAccess && dictation.settings.keyClicksEnabled {
            UIDevice.current.playInputClick()
        }
        let strength = dictation.settings.hapticStrength
        if hasFullAccess && strength != .off {
            keyTickDriver.tick(strength: strength)
        }
    }

    func keyPlaneDidTriggerSelectionHaptic() {
        trackpadHaptics.trigger(.characterStep)
    }

    func keyPlaneDidTriggerTrackpadHaptic(_ kind: TrackpadHapticKind) {
        trackpadHaptics.trigger(kind)
    }

    func keyPlaneDidTapCharacter(_ charText: String) {
        clearSwipeUndoState()
        dictation.clearUndo()
        activeSwipePreview = nil
        onInsertText?(charText)
        refreshSuggestions()
    }

    func keyPlaneDidTapShift() {
        clearSwipeUndoState()
        var next = model
        next.tapShift(now: Date().timeIntervalSince1970)
        model = next
        onModelChanged?(next)
    }

    func keyPlaneDidTogglePage() {
        clearSwipeUndoState()
        var next = model
        next.toggleNumbersAndLetters()
        model = next
        onModelChanged?(next)
    }

    func keyPlaneDidToggleSymbols() {
        clearSwipeUndoState()
        var next = model
        next.toggleSymbolsAndNumbers()
        model = next
        onModelChanged?(next)
    }

    func keyPlaneDidTapSpace() {
        clearSwipeUndoState()
        dictation.clearUndo()
        // Auto-apply highlighted autocorrect when pressing space if autoCorrectEnabled.
        if dictation.settings.autoCorrectEnabled,
           let token = currentTypedWord(),
           !SwipeLexicon.shared.contains(token),
           let best = bestCorrection(for: token),
           best.caseInsensitiveCompare(token) != .orderedSame {
            for _ in 0..<token.count {
                textProxyProvider().deleteBackward()
            }
            textProxyProvider().insertText(best)
        }
        onSpace?()
        refreshSuggestions()
    }

    func keyPlaneDidTapReturn() {
        clearSwipeUndoState()
        dictation.clearUndo()
        onReturn?()
        refreshSuggestions()
    }

    func keyPlaneDidDeleteBackward(fromHoldRepeat: Bool) {
        if !fromHoldRepeat, let swipedInserted = lastSwipedInsertedText, !swipedInserted.isEmpty {
            let before = textProxyProvider().documentContextBeforeInput ?? ""
            if before.hasSuffix(swipedInserted) {
                for _ in 0..<swipedInserted.count {
                    textProxyProvider().deleteBackward()
                }
                clearSwipeUndoState()
                var next = model
                next.syncShiftToContext(beforeCursor: textProxyProvider().documentContextBeforeInput)
                model = next
                onModelChanged?(next)
                refreshSuggestions()
                return
            }
        }
        clearSwipeUndoState()
        dictation.clearUndo()
        onDeleteBackward?()
        refreshSuggestions()
    }

    func keyPlaneDidDeleteWordSwipeChanged() {
        clearSwipeUndoState()
        dictation.clearUndo()
        var next = model
        next.syncShiftToContext(beforeCursor: textProxyProvider().documentContextBeforeInput)
        model = next
        onModelChanged?(next)
        refreshSuggestions()
    }

    func keyPlaneDidUpdateSwipePreview(_ word: String?) {
        activeSwipePreview = word
        refreshSuggestions()
    }

    func keyPlaneDidCompleteSwipe(_ candidates: [SwipeDecoder.Candidate], fallbackStartChar: String) {
        activeSwipePreview = nil
        dictation.clearUndo()

        guard let top = candidates.first else {
            onInsertText?(fallbackStartChar)
            refreshSuggestions()
            return
        }

        let formattedTop = formatSwipedCandidate(top.word)
        let before = textProxyProvider().documentContextBeforeInput ?? ""
        let needsLeadingSpace: String
        if let last = before.last, !last.isWhitespace && !last.isNewline && last != "(" && last != "[" && last != "\"" && last != "'" {
            needsLeadingSpace = " "
        } else {
            needsLeadingSpace = ""
        }
        let inserted = needsLeadingSpace + formattedTop
        textProxyProvider().insertText(inserted)

        var next = model
        next.didInsertCharacter(formattedTop)
        next.syncShiftToContext(beforeCursor: textProxyProvider().documentContextBeforeInput)
        model = next
        onModelChanged?(next)

        lastSwipedCandidates = candidates
        lastSwipedInsertedText = inserted
        refreshSuggestions()
    }

    // MARK: - Suggestions & Undo

    private func refreshSuggestions() {
        let showsUndo = dictation.lastUndo != nil

        var slots: [KeyboardStripView.SuggestionSlot] = []
        if let preview = activeSwipePreview, !preview.isEmpty {
            slots = [
                KeyboardStripView.SuggestionSlot(text: preview, isHighlighted: true),
            ]
        } else if !lastSwipedCandidates.isEmpty {
            slots = lastSwipedCandidates.enumerated().map { idx, cand in
                KeyboardStripView.SuggestionSlot(
                    text: formatSwipedCandidate(cand.word),
                    isHighlighted: idx == 0
                )
            }
        } else if let word = currentTypedWord(), !word.isEmpty {
            let nsWord = word as NSString
            let range = NSRange(location: 0, length: nsWord.length)
            let completions = textChecker.completions(forPartialWordRange: range, in: word, language: "en_US") ?? []
            let correction = bestCorrection(for: word)

            var items: [String] = []
            if let correction, correction.caseInsensitiveCompare(word) != .orderedSame {
                items = [word, correction]
                for comp in completions where comp.caseInsensitiveCompare(correction) != .orderedSame {
                    if items.count < 3 { items.append(comp) }
                }
            } else {
                items.append(word)
                for comp in completions where comp.caseInsensitiveCompare(word) != .orderedSame {
                    if items.count < 3 { items.append(comp) }
                }
            }
            slots = items.enumerated().map { idx, item in
                let isHighlight = (idx == 1 && correction != nil)
                return KeyboardStripView.SuggestionSlot(text: item, isHighlighted: isHighlight)
            }
        }

        stripView.configure(
            suggestions: slots,
            showsUndo: showsUndo,
            bannerMessage: dictation.bannerMessage,
            bannerActionable: dictation.showOpenSettingsAction,
            isWarmReady: dictation.isWarmHostReady,
            translateEnabled: dictation.settings.translateEnabled,
            translateTargetCode: dictation.settings.translateTargetCode
        )
    }

    private func handleSuggestionTap(at index: Int, text: String) {
        playFunctionHaptic(.light)
        let proxy = textProxyProvider()

        if let prevSwiped = lastSwipedInsertedText, !prevSwiped.isEmpty,
           let before = proxy.documentContextBeforeInput,
           before.hasSuffix(prevSwiped) {
            let hadLeadingSpace = prevSwiped.hasPrefix(" ")
            for _ in 0..<prevSwiped.count {
                proxy.deleteBackward()
            }
            let replacement = (hadLeadingSpace ? " " : "") + text
            proxy.insertText(replacement)
            lastSwipedInsertedText = replacement
            refreshSuggestions()
            return
        }

        if let token = currentTypedWord(), !token.isEmpty {
            for _ in 0..<token.count {
                proxy.deleteBackward()
            }
            proxy.insertText(text + " ")
            clearSwipeUndoState()
            var next = model
            next.syncShiftToContext(beforeCursor: proxy.documentContextBeforeInput)
            model = next
            onModelChanged?(next)
            refreshSuggestions()
        }
    }

    private func performDictationUndo() {
        guard let undo = dictation.lastUndo else { return }
        let proxy = textProxyProvider()
        let before = proxy.documentContextBeforeInput ?? ""
        let after = proxy.documentContextAfterInput ?? ""
        guard let plan = undo.plan(before: before, after: after, selected: proxy.selectedText) else {
            dictation.clearUndo()
            return
        }
        playFunctionHaptic(.medium)
        if plan.toEnd != 0 {
            proxy.adjustTextPosition(byCharacterOffset: plan.toEnd)
        }
        for _ in 0..<plan.deleteCount {
            proxy.deleteBackward()
        }
        if plan.back != 0 {
            proxy.adjustTextPosition(byCharacterOffset: plan.back)
        }
        dictation.clearUndo()
        var next = model
        next.syncShiftToContext(beforeCursor: proxy.documentContextBeforeInput)
        model = next
        onModelChanged?(next)
        refreshSuggestions()
    }

    private func formatSwipedCandidate(_ word: String) -> String {
        if word.lowercased() == "i" { return "I" }
        switch model.shift {
        case .off: return word
        case .shifted: return word.prefix(1).uppercased() + word.dropFirst()
        case .capsLock: return word.uppercased()
        }
    }

    private func clearSwipeUndoState() {
        lastSwipedCandidates.removeAll()
        lastSwipedInsertedText = nil
    }

    private func currentTypedWord() -> String? {
        guard let before = textProxyProvider().documentContextBeforeInput, !before.isEmpty else { return nil }
        var token = ""
        for ch in before.reversed() {
            if ch.isLetter || ch == "'" || ch == "’" {
                token.append(ch)
            } else {
                break
            }
        }
        guard !token.isEmpty else { return nil }
        return String(token.reversed())
    }

    private func bestCorrection(for word: String) -> String? {
        guard word.count >= 2 else { return nil }
        let ns = word as NSString
        let misspelled = textChecker.rangeOfMisspelledWord(in: word, range: NSRange(location: 0, length: ns.length), startingAt: 0, wrap: false, language: "en_US")
        guard misspelled.location != NSNotFound else { return nil }
        let guesses = textChecker.guesses(forWordRange: misspelled, in: word, language: "en_US")
        return guesses?.first
    }

    private func playFunctionHaptic(_ overrideStrength: KeyHapticStrength? = nil) {
        guard hasFullAccess else { return }
        let strength = overrideStrength ?? dictation.settings.hapticStrength
        guard strength != .off else { return }
        keyTickDriver.tick(strength: strength)
    }
}
