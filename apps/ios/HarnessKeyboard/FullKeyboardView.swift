// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Root UIKit keyboard surface coordinating the Liquid Glass backdrop, top suggestion & voice strip,
/// style/translation popup menu, animated recording strip, tactile key plane, autocorrect,
/// swipe typing, stats recording, haptics, and clicks.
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

    var keyboardType: UIKeyboardType = .default {
        didSet {
            if keyboardType != oldValue {
                refreshSuggestions()
            }
        }
    }

    var autocorrectionType: UITextAutocorrectionType = .default {
        didSet {
            if autocorrectionType != oldValue {
                refreshSuggestions()
            }
        }
    }

    var isSecureTextEntry: Bool = false {
        didSet {
            if isSecureTextEntry != oldValue {
                refreshSuggestions()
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
    private let autocorrect = AutocorrectEngine()
    private let adaptiveTouch = AdaptiveTouchController()
    private let typingLearning = TypingLearningStore.shared

    private let backdropView = KeyboardBackdropView()
    private let stripView = KeyboardStripView()
    private let recordingStripView = KeyboardRecordingStripView()
    private let keyPlaneView = KeyboardKeyPlaneView()
    private let styleMenuView = DictationStyleMenuView()

    private var palette: FullKeyboardPalette
    private var lastSwipedCandidates: [SwipeDecoder.Candidate] = []
    private var lastSwipedInsertedText: String?
    private var activeSwipePreview: String?
    private var lastContextPrefix: String = ""
    private var tokenTaps: [CGPoint?] = []
    private var erasedWordBeforeRetype: String?
    private var isErasingCurrentWord = false
    private var previousCommittedWord: String?

    init(
        initialModel: FullKeyboardModel,
        dictation: KeyboardLocalDictation,
        textTargetProvider: @escaping () -> (any KeyboardTextEditingTarget)
    ) {
        self.model = initialModel
        self.dictation = dictation
        self.textProxyProvider = textTargetProvider
        self.palette = FullKeyboardPalette(
            isDark: FullKeyboardPalette.isDark(traits: UITraitCollection.current),
            theme: dictation.settings.keyColorTheme
        )

        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = false

        addSubview(backdropView)
        addSubview(stripView)
        addSubview(recordingStripView)
        addSubview(keyPlaneView)
        addSubview(globeButton)
        addSubview(styleMenuView)

        recordingStripView.isHidden = true
        recordingStripView.alpha = 0

        keyPlaneView.delegate = self

        wireCallbacks()
        syncSettings()
        applyPalette(FullKeyboardPalette(
            isDark: FullKeyboardPalette.isDark(traits: traitCollection),
            theme: dictation.settings.keyColorTheme
        ))

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: FullKeyboardView, _) in
            let next = FullKeyboardPalette(
                isDark: FullKeyboardPalette.isDark(traits: view.traitCollection),
                theme: view.dictation.settings.keyColorTheme
            )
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
        styleMenuView.dismiss()
        keyTickDriver.tearDown()
        trackpadHaptics.tearDown()
    }

    func beginTypingSession() {
        syncSettings()
        adaptiveTouch.beginSession()
        typingLearning.applyResetIfNeeded()
        tokenTaps.removeAll(keepingCapacity: true)
        erasedWordBeforeRetype = nil
        isErasingCurrentWord = false
        previousCommittedWord = nil
    }

    func flushLearning() {
        adaptiveTouch.save()
        typingLearning.flush()
    }

    func syncSettings() {
        let s = dictation.settings
        autocorrect.isEnabled = s.autoCorrectEnabled
        adaptiveTouch.applyResetIfNeeded()
        typingLearning.applyResetIfNeeded()
        let customTargets = DictationTextFormatter.parseReplacements(s.replacements)
            .map(\.to)
            .filter { !$0.isEmpty }
        autocorrect.setCustomVocabulary(customTargets)
        if !customTargets.isEmpty {
            SwipeLexicon.shared.registerCustomWords(customTargets)
        }
        styleMenuView.currentStyle = DictationStyleChoice.from(settings: s)
        styleMenuView.translateEnabled = s.translateEnabled
        styleMenuView.translateTargetCode = s.translateTargetCode

        let desiredPalette = FullKeyboardPalette(
            isDark: FullKeyboardPalette.isDark(traits: traitCollection),
            theme: s.keyColorTheme
        )
        if desiredPalette != palette {
            applyPalette(desiredPalette)
        }
        setNeedsLayout()
    }

    func updateSupplementaryLexicon(terms: [String], shortcuts: [String: String]) {
        autocorrect.updateLexicon(terms: terms, shortcuts: shortcuts)
        let singleWords = (terms + Array(shortcuts.values)).filter { !$0.contains(" ") }
        if !singleWords.isEmpty {
            SwipeLexicon.shared.registerCustomWords(singleWords)
        }
        refreshSuggestions()
    }

    func textContextDidChange() {
        let before = textProxyProvider().documentContextBeforeInput ?? ""
        if before != lastContextPrefix {
            lastContextPrefix = before
        }
        if AutocorrectEngine.currentToken(in: before) == nil && !tokenTaps.isEmpty {
            tokenTaps.removeAll(keepingCapacity: true)
            isErasingCurrentWord = false
        }
        autocorrect.clearAppliedCorrectionIfMoved(beforeInput: before)
        refreshSuggestions()
    }

    func refreshDictationUI() {
        syncSettings()
        let isRecordingPhase = dictation.phase.isUIActive
        let wasHidden = recordingStripView.isHidden

        if isRecordingPhase {
            styleMenuView.dismiss()
            let status: String
            switch dictation.phase {
            case .starting: status = "Starting mic…"
            case .recording(let viaWarm): status = viaWarm ? "Cohere listening…" : "Listening…"
            case .transcribing: status = "Transcribing…"
            case .translating: status = "Translating…"
            case .idle, .armed: status = ""
            }
            let isStarting = dictation.phase == .starting
            let isProcessing = (dictation.phase == .transcribing || dictation.phase == .translating)
            let isRecording = (dictation.phase == .recording(viaWarmHost: false) || dictation.phase == .recording(viaWarmHost: true))
            recordingStripView.update(
                statusText: status,
                settledLiveText: dictation.liveSettledText,
                volatileLiveText: dictation.liveVolatileText,
                level: dictation.liveLevel,
                isStarting: isStarting,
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
            isCompactHeight: isCompact,
            showsNumberRow: dictation.settings.numberRowEnabled,
            showsCommaPeriodKeys: dictation.settings.commaPeriodKeysEnabled
        )
        keyPlaneView.layout = built
        keyPlaneView.frame = bounds
        stripView.frame = built.stripFrame
        recordingStripView.frame = built.stripFrame
        styleMenuView.frame = bounds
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

        stripView.onSelectSuggestion = { [weak self] _, chosen in
            self?.handleSuggestionTap(chosen)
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

        stripView.onVoicePress = { [weak self] in
            guard let self else { return }
            self.dictation.armCaptureOnPress(hasFullAccess: self.hasFullAccess)
        }
        stripView.onVoicePressAbandoned = { [weak self] in
            self?.dictation.discardArmedCapture()
        }
        stripView.onVoiceTap = { [weak self] in
            guard let self else { return }
            self.playFunctionHaptic()
            self.dictation.handleMicTap(hasFullAccess: self.hasFullAccess)
        }
        stripView.onVoiceHold = { [weak self] in
            guard let self else { return }
            self.playFunctionHaptic(.medium)
            self.dictation.beginHoldToTalk(hasFullAccess: self.hasFullAccess)
        }
        stripView.onVoiceHoldRelease = { [weak self] in
            self?.dictation.finishDictation()
        }

        stripView.onVoiceMenuOpen = { [weak self] anchorInStrip, pointInStrip in
            guard let self else { return }
            let anchorInRoot = self.convert(anchorInStrip, from: self.stripView)
            let pointInRoot = self.convert(pointInStrip, from: self.stripView)
            self.syncSettings()
            self.bringSubviewToFront(self.styleMenuView)
            self.styleMenuView.present(above: anchorInRoot, in: self.bounds.size)
            self.styleMenuView.handleDrag(at: pointInRoot)
            self.trackpadHaptics.trigger(.characterStep)
        }
        stripView.onVoiceMenuDrag = { [weak self] pointInStrip in
            guard let self else { return }
            let pt = self.convert(pointInStrip, from: self.stripView)
            self.styleMenuView.handleDrag(at: pt)
        }
        stripView.onVoiceMenuRelease = { [weak self] pointInStrip in
            guard let self else { return }
            let pt = self.convert(pointInStrip, from: self.stripView)
            self.styleMenuView.handleRelease(at: pt)
        }

        styleMenuView.onHoverChanged = { [weak self] in
            self?.trackpadHaptics.trigger(.characterStep)
        }
        styleMenuView.onSelectStyle = { [weak self] choice in
            self?.playFunctionHaptic(.light)
            self?.dictation.setStyle(choice)
        }
        styleMenuView.onToggleTranslate = { [weak self] enabled in
            self?.playFunctionHaptic(.light)
            self?.dictation.setTranslateEnabled(enabled)
            self?.keyPlaneView.refreshKeys()
        }
        styleMenuView.onSelectTranslateTarget = { [weak self] code in
            self?.playFunctionHaptic(.light)
            self?.dictation.setTranslateTarget(code: code)
            self?.keyPlaneView.refreshKeys()
        }
        styleMenuView.onOpenApp = { [weak self] in
            self?.playFunctionHaptic(.medium)
            self?.dictation.openKeyboardSetupInHostApp()
        }

        recordingStripView.onCancel = { [weak self] in
            self?.playFunctionHaptic(.light)
            self?.dictation.cancel()
        }
        recordingStripView.onDone = { [weak self] in
            self?.playFunctionHaptic(.medium)
            self?.dictation.finishDictation()
        }
        stripView.onSelectionAction = { [weak self] action in
            self?.keyPlaneView.applySelectionAction(action)
        }
    }

    private func applyPalette(_ next: FullKeyboardPalette) {
        palette = next
        stripView.palette = next
        recordingStripView.palette = next
        keyPlaneView.palette = next
        styleMenuView.palette = next
        setNeedsDisplay()
    }

    private func refreshLayoutAndPlane() {
        let isCompact = traitCollection.verticalSizeClass == .compact || bounds.height < 230
        keyPlaneView.layout = KeyboardPlaneLayout.build(
            size: bounds.size,
            page: model.page,
            needsInputModeSwitchKey: needsInputModeSwitchKey,
            returnKeyType: returnKeyType,
            isCompactHeight: isCompact,
            showsNumberRow: dictation.settings.numberRowEnabled,
            showsCommaPeriodKeys: dictation.settings.commaPeriodKeysEnabled
        )
        keyPlaneView.refreshKeys()
        setNeedsLayout()
    }

    private func setRecordingStripVisible(_ visible: Bool) {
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
                    if self.dictation.phase.isUIActive {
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
                    if !self.dictation.phase.isUIActive {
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
    var isQuickAccentsEnabled: Bool { dictation.settings.quickAccentsEnabled }
    var isTwoThumbSelectionEnabled: Bool { dictation.settings.twoThumbSelectionEnabled }

    var spaceBarSubtitle: String {
        if dictation.settings.translateEnabled {
            let target = TranslationTarget.find(code: dictation.settings.translateTargetCode)
            return "CodeGraff · \(target.shortCode)"
        }
        return "CodeGraff"
    }

    var textTarget: any KeyboardTextEditingTarget { textProxyProvider() }

    private var isLearningFieldEligible: Bool {
        guard !isSecureTextEntry, autocorrectionType != .no else { return false }
        switch keyboardType {
        case .URL, .emailAddress, .webSearch, .asciiCapableNumberPad, .numberPad, .phonePad, .decimalPad:
            return false
        default:
            return true
        }
    }

    private func currentPersonalOffsets() -> [Character: CGVector] {
        guard dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible else { return [:] }
        return adaptiveTouch.offsets(for: keyPlaneView.layout)
    }

    func keyPlaneResolveKey(at point: CGPoint) -> DynamicKeyTargeting.Resolution? {
        adaptiveTouch.sync(layout: keyPlaneView.layout)
        let offsets = currentPersonalOffsets()
        let before = textProxyProvider().documentContextBeforeInput
        return DynamicKeyTargeting.resolveKey(
            at: point,
            layout: keyPlaneView.layout,
            beforeInput: before,
            dynamicEnabled: dictation.settings.dynamicKeyTargetsEnabled
                && dictation.settings.autoCorrectEnabled
                && isLearningFieldEligible,
            isCapsLock: model.shift == .capsLock,
            personalOffsets: offsets
        )
    }

    func keyPlaneDidPressKeyDown(_ kind: KeyboardKeyKind) {
        styleMenuView.dismiss()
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

    func keyPlaneDidTapCharacter(_ event: KeyboardTapEvent) {
        clearSwipeUndoState()
        dictation.clearUndo()
        activeSwipePreview = nil
        KeyboardStatsStore.shared.recordCharacter()

        let charText = event.text
        let closingPunct: Set<String> = [".", ",", "!", "?", ";", ":", ")", "]"]
        if closingPunct.contains(charText) {
            commitCurrentWordOnBoundary(triggerChar: charText)
            onInsertText?(charText)
            refreshSuggestions()
            return
        }

        if !charText.trimmingCharacters(in: .whitespaces).isEmpty {
            autocorrect.clearAppliedCorrectionIfMoved(beforeInput: textProxyProvider().documentContextBeforeInput)
        }

        let shouldTrackLearning = dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible
        if charText.count == 1, let ch = charText.first, (ch.isLetter || ch == "'" || ch == "’") {
            isErasingCurrentWord = false
            let usable = !event.claimed && !event.slid
            tokenTaps.append(usable ? event.point : nil)
            if shouldTrackLearning, model.page == .letters, ch.isASCII, ch.isLetter {
                adaptiveTouch.recordTap(letter: ch, point: event.point, usable: usable, layout: keyPlaneView.layout)
            }
        } else {
            tokenTaps.removeAll(keepingCapacity: true)
            erasedWordBeforeRetype = nil
            isErasingCurrentWord = false
            adaptiveTouch.forget()
        }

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
        commitCurrentWordOnBoundary(triggerChar: " ")
        onSpace?()
        refreshSuggestions()
    }

    func keyPlaneDidTapReturn() {
        clearSwipeUndoState()
        dictation.clearUndo()
        commitCurrentWordOnBoundary(triggerChar: "\n")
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
                tokenTaps.removeAll(keepingCapacity: true)
                erasedWordBeforeRetype = nil
                isErasingCurrentWord = false
                adaptiveTouch.forget()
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
        let beforeDelete = textProxyProvider().documentContextBeforeInput ?? ""
        if dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible {
            adaptiveTouch.willDelete(before: beforeDelete)
            if !fromHoldRepeat, !isErasingCurrentWord, let erasing = AutocorrectEngine.currentToken(in: beforeDelete) {
                erasedWordBeforeRetype = erasing
                isErasingCurrentWord = true
            }
        }
        if !tokenTaps.isEmpty {
            tokenTaps.removeLast()
        }
        onDeleteBackward?()
        autocorrect.clearAppliedCorrectionIfMoved(beforeInput: textProxyProvider().documentContextBeforeInput)
        refreshSuggestions()
    }

    private func commitCurrentWordOnBoundary(triggerChar: String?) {
        let proxy = textProxyProvider()
        let before = proxy.documentContextBeforeInput ?? ""
        let token = AutocorrectEngine.currentToken(in: before)
        let didAutocorrect = applyPendingAutocorrectIfNeeded()
        if !didAutocorrect, let token, !token.isEmpty {
            KeyboardStatsStore.shared.recordTypedWord()
        }

        let shouldTrackLearning = dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible
        if shouldTrackLearning {
            let afterBefore = proxy.documentContextBeforeInput ?? before
            if didAutocorrect, let replacement = autocorrect.appliedCorrection?.corrected {
                adaptiveTouch.finishWord(token: token, corrected: replacement, before: afterBefore)
                previousCommittedWord = replacement
                erasedWordBeforeRetype = nil
            } else if let token, !token.isEmpty {
                adaptiveTouch.finishWord(token: token, corrected: nil, before: afterBefore)
                typingLearning.recordCommittedWord(token, previousWord: previousCommittedWord)
                if let erased = erasedWordBeforeRetype, erased.caseInsensitiveCompare(token) != .orderedSame {
                    typingLearning.recordCorrection(kind: .retyped, typed: erased, final: token)
                }
                previousCommittedWord = token
                erasedWordBeforeRetype = nil
            } else if triggerChar == "\n" || triggerChar == "." || triggerChar == "!" || triggerChar == "?" {
                previousCommittedWord = nil
                erasedWordBeforeRetype = nil
                adaptiveTouch.forget()
            }
        } else {
            erasedWordBeforeRetype = nil
        }

        if triggerChar == "." || triggerChar == "!" || triggerChar == "?" || triggerChar == "\n" {
            previousCommittedWord = nil
        }
        tokenTaps.removeAll(keepingCapacity: true)
        isErasingCurrentWord = false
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

    func keyPlaneDidUpdateSelection(_ presentation: TrackpadSelectionPresentation?) {
        stripView.setSelectionPresentation(presentation)
    }

    func keyPlaneDidCompleteSwipe(_ candidates: [SwipeDecoder.Candidate], fallbackStartChar: String) {
        activeSwipePreview = nil
        dictation.clearUndo()

        guard let top = candidates.first else {
            KeyboardStatsStore.shared.recordCharacter()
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
        KeyboardStatsStore.shared.recordSwipedWord()

        var next = model
        next.didInsertCharacter(formattedTop)
        next.syncShiftToContext(beforeCursor: textProxyProvider().documentContextBeforeInput)
        model = next
        onModelChanged?(next)

        lastSwipedCandidates = candidates
        lastSwipedInsertedText = inserted
        refreshSuggestions()
    }

    // MARK: - Suggestions, Autocorrect & Undo

    @discardableResult
    private func applyPendingAutocorrectIfNeeded() -> Bool {
        let proxy = textProxyProvider()
        guard let before = proxy.documentContextBeforeInput,
              let token = AutocorrectEngine.currentToken(in: before),
              let replacement = autocorrect.autoReplacement(
                for: token,
                in: before,
                autocorrectionType: autocorrectionType,
                keyboardType: keyboardType,
                tokenTaps: tokenTaps,
                layout: keyPlaneView.layout,
                personalOffsets: currentPersonalOffsets()
              ) else {
            return false
        }

        for _ in 0..<token.count {
            proxy.deleteBackward()
        }
        proxy.insertText(replacement)
        let computedAnchor = String(before.dropLast(token.count)) + replacement
        let updatedBefore = (proxy.documentContextBeforeInput?.hasSuffix(replacement) == true ? proxy.documentContextBeforeInput : nil) ?? computedAnchor
        autocorrect.recordAppliedCorrection(
            original: token,
            corrected: replacement,
            textBeforeAfterReplacement: updatedBefore
        )
        KeyboardStatsStore.shared.recordTypedWord()
        KeyboardStatsStore.shared.recordAutocorrectionApplied()
        return true
    }

    private func refreshSuggestions() {
        let showsUndo = dictation.lastUndo != nil

        var items: [KeyboardSuggestion] = []
        if let preview = activeSwipePreview, !preview.isEmpty {
            items = [
                KeyboardSuggestion(displayText: preview, replacement: preview, kind: .primary(autoReplace: true)),
            ]
        } else if !lastSwipedCandidates.isEmpty {
            items = lastSwipedCandidates.enumerated().map { idx, cand in
                let formatted = formatSwipedCandidate(cand.word)
                return KeyboardSuggestion(
                    displayText: formatted,
                    replacement: formatted,
                    kind: idx == 0 ? .primary(autoReplace: true) : .swiped
                )
            }
        } else {
            let before = textProxyProvider().documentContextBeforeInput
            let isUpperStart = model.page == .letters && model.shift != .off
            items = autocorrect.suggestions(
                beforeInput: before,
                autocorrectionType: autocorrectionType,
                keyboardType: keyboardType,
                capitalizesNext: isUpperStart,
                tokenTaps: tokenTaps,
                layout: keyPlaneView.layout,
                personalOffsets: currentPersonalOffsets()
            )
        }

        stripView.configure(
            suggestions: items,
            showsUndo: showsUndo,
            bannerMessage: dictation.bannerMessage,
            bannerActionable: dictation.showOpenSettingsAction,
            isWarmReady: dictation.isWarmHostReady,
            translateEnabled: dictation.settings.translateEnabled,
            translateTargetCode: dictation.settings.translateTargetCode
        )
    }

    private func handleSuggestionTap(_ suggestion: KeyboardSuggestion) {
        playFunctionHaptic(.light)
        let proxy = textProxyProvider()

        if suggestion.kind == .revert,
           let reverted = autocorrect.consumeRevert(),
           let before = proxy.documentContextBeforeInput,
           before.hasSuffix(reverted.corrected) {
            for _ in 0..<reverted.corrected.count {
                proxy.deleteBackward()
            }
            proxy.insertText(reverted.original)
            if dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible {
                adaptiveTouch.recordUndone()
                typingLearning.recordCorrection(kind: .undone, typed: reverted.corrected, final: reverted.original)
            }
            tokenTaps.removeAll(keepingCapacity: true)
            erasedWordBeforeRetype = nil
            previousCommittedWord = reverted.original
            KeyboardStatsStore.shared.recordAutocorrectionReverted()
            refreshSuggestions()
            return
        }

        if let prevSwiped = lastSwipedInsertedText, !prevSwiped.isEmpty,
           let before = proxy.documentContextBeforeInput,
           before.hasSuffix(prevSwiped) {
            let hadLeadingSpace = prevSwiped.hasPrefix(" ")
            for _ in 0..<prevSwiped.count {
                proxy.deleteBackward()
            }
            let replacement = (hadLeadingSpace ? " " : "") + suggestion.replacement
            proxy.insertText(replacement)
            lastSwipedInsertedText = replacement
            refreshSuggestions()
            return
        }

        if suggestion.kind == .keepLiteral {
            let before = proxy.documentContextBeforeInput
            autocorrect.suppressAndKeep(suggestion.replacement)
            if let token = currentTypedWord(), !token.isEmpty {
                KeyboardStatsStore.shared.recordTypedWord()
                if dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible {
                    adaptiveTouch.recordKept(token: token, before: before)
                    typingLearning.recordCorrection(kind: .keptTyped, typed: token, final: token)
                    typingLearning.recordCommittedWord(token, previousWord: previousCommittedWord)
                }
                previousCommittedWord = token
            }
            tokenTaps.removeAll(keepingCapacity: true)
            erasedWordBeforeRetype = nil
            proxy.insertText(" ")
            clearSwipeUndoState()
            var next = model
            next.syncShiftToContext(beforeCursor: proxy.documentContextBeforeInput)
            model = next
            onModelChanged?(next)
            refreshSuggestions()
            return
        }

        if suggestion.kind == .nextWord || suggestion.kind == .secondary,
           currentTypedWord() == nil {
            if dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible {
                typingLearning.recordCommittedWord(suggestion.replacement, previousWord: previousCommittedWord)
                previousCommittedWord = suggestion.replacement
            }
            proxy.insertText(suggestion.replacement + " ")
            KeyboardStatsStore.shared.recordTypedWord()
            clearSwipeUndoState()
            var next = model
            next.syncShiftToContext(beforeCursor: proxy.documentContextBeforeInput)
            model = next
            onModelChanged?(next)
            refreshSuggestions()
            return
        }

        if let token = currentTypedWord(), !token.isEmpty {
            let before = proxy.documentContextBeforeInput ?? ""
            for _ in 0..<token.count {
                proxy.deleteBackward()
            }
            proxy.insertText(suggestion.replacement + " ")
            KeyboardStatsStore.shared.recordTypedWord()
            if suggestion.willAutoReplace {
                KeyboardStatsStore.shared.recordAutocorrectionApplied()
            }
            if dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible {
                let overCorrection = autocorrect.autoReplacement(
                    for: token,
                    in: before,
                    autocorrectionType: autocorrectionType,
                    keyboardType: keyboardType,
                    tokenTaps: tokenTaps,
                    layout: keyPlaneView.layout,
                    personalOffsets: currentPersonalOffsets()
                ) != nil && suggestion.kind == .secondary
                adaptiveTouch.recordPicked(
                    token: token,
                    replacement: suggestion.replacement,
                    overCorrection: overCorrection,
                    before: before
                )
                typingLearning.recordCorrection(kind: .picked, typed: token, final: suggestion.replacement)
                typingLearning.recordCommittedWord(suggestion.replacement, previousWord: previousCommittedWord)
                previousCommittedWord = suggestion.replacement
            }
            tokenTaps.removeAll(keepingCapacity: true)
            erasedWordBeforeRetype = nil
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
        return AutocorrectEngine.currentToken(in: before)
    }

    private func playFunctionHaptic(_ overrideStrength: KeyHapticStrength? = nil) {
        guard hasFullAccess else { return }
        let strength = overrideStrength ?? dictation.settings.hapticStrength
        guard strength != .off else { return }
        keyTickDriver.tick(strength: strength)
    }
}
