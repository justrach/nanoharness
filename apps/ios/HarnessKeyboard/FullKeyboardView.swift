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

    var enablesReturnKeyAutomatically: Bool = false {
        didSet {
            if enablesReturnKeyAutomatically != oldValue {
                keyPlaneView.refreshKeys()
            }
        }
    }

    var hasDocumentText: Bool = true {
        didSet {
            if hasDocumentText != oldValue {
                keyPlaneView.refreshKeys()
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
    private let oneHandedGutterView = UIView()
    private let oneHandedExpandButton = UIButton(type: .system)
    private let oneHandedFlipButton = UIButton(type: .system)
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
    private var lastInsertionAppendedAutoSpace = false
    private var lastDoubleSpacePeriodAnchor: String?
    private var liveDictationOverlay: LiveDictationOverlayView?
    private var wordsRevealMask: StripRevealMask?
    private var isShowingRecordingUI = false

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
        setupOneHandedGutter()
        addSubview(oneHandedGutterView)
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
        if !dictation.phase.isUIActive {
            endStripRevealMasks()
            removeLiveDictationOverlay(animated: false)
        }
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
        lastInsertionAppendedAutoSpace = false
        lastDoubleSpacePeriodAnchor = nil
    }

    func recordDoubleSpacePeriodApplied(anchor: String?) {
        lastDoubleSpacePeriodAnchor = anchor
        lastInsertionAppendedAutoSpace = false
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
        var swipeVocab = customTargets
        let personalWords = typingLearning.topPersonalWords(minCount: 2, limit: 200)
        if !personalWords.isEmpty {
            swipeVocab.append(contentsOf: personalWords)
        }
        if !swipeVocab.isEmpty {
            SwipeLexicon.shared.registerCustomWords(swipeVocab)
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
        if !before.hasSuffix(" ") {
            lastInsertionAppendedAutoSpace = false
        }
        if let anchor = lastDoubleSpacePeriodAnchor, before != anchor {
            lastDoubleSpacePeriodAnchor = nil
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
        let overlayEnabled = dictation.settings.liveWordsOverlayEnabled
        recordingStripView.showsInlinePreview = !overlayEnabled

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
            if !isShowingRecordingUI {
                setRecordingTakeover(true)
            }
            if overlayEnabled {
                syncLiveDictationOverlay(placeholder: status.isEmpty ? LiveDictationOverlayView.defaultPlaceholder : status)
            } else {
                removeLiveDictationOverlay(animated: true)
            }
        } else if isShowingRecordingUI {
            setRecordingTakeover(false)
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
            showsCommaPeriodKeys: dictation.settings.commaPeriodKeysEnabled,
            keyboardType: keyboardType,
            handedness: dictation.settings.handedness
        )
        keyPlaneView.layout = built
        keyPlaneView.frame = bounds
        stripView.frame = built.stripFrame
        recordingStripView.frame = built.stripFrame
        styleMenuView.frame = bounds
        layoutOneHandedGutter(built: built)
        if let globeKey = built.key(for: .globe) {
            globeButton.isHidden = false
            globeButton.frame = globeKey.frame
        } else {
            globeButton.isHidden = true
            globeButton.frame = .zero
        }
        layoutLiveDictationOverlay(built: built, isCompact: isCompact)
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
        liveDictationOverlay?.palette = next
        for btn in [oneHandedExpandButton, oneHandedFlipButton] {
            btn.tintColor = next.keyText
            btn.backgroundColor = next.functionFill
        }
        setNeedsDisplay()
    }

    private func setupOneHandedGutter() {
        oneHandedGutterView.isHidden = true
        oneHandedGutterView.backgroundColor = .clear

        let symConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        oneHandedExpandButton.setImage(UIImage(systemName: "chevron.left.2", withConfiguration: symConfig), for: .normal)
        oneHandedExpandButton.accessibilityLabel = "Return to full-width keyboard"
        oneHandedExpandButton.layer.cornerRadius = 12
        oneHandedExpandButton.layer.cornerCurve = .continuous
        oneHandedExpandButton.addTarget(self, action: #selector(expandOneHandedTapped), for: .touchUpInside)

        oneHandedFlipButton.setImage(UIImage(systemName: "arrow.left.arrow.right", withConfiguration: symConfig), for: .normal)
        oneHandedFlipButton.accessibilityLabel = "Switch keyboard side"
        oneHandedFlipButton.layer.cornerRadius = 12
        oneHandedFlipButton.layer.cornerCurve = .continuous
        oneHandedFlipButton.addTarget(self, action: #selector(flipOneHandedSideTapped), for: .touchUpInside)

        oneHandedGutterView.addSubview(oneHandedExpandButton)
        oneHandedGutterView.addSubview(oneHandedFlipButton)
    }

    private func layoutOneHandedGutter(built: KeyboardPlaneLayout) {
        guard let gutter = built.oneHandedGutterFrame, gutter.width >= 36 else {
            oneHandedGutterView.isHidden = true
            oneHandedGutterView.frame = .zero
            return
        }
        oneHandedGutterView.isHidden = false
        oneHandedGutterView.frame = gutter
        let expandSymbol = built.handedness == .left ? "chevron.right.2" : "chevron.left.2"
        let symConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        oneHandedExpandButton.setImage(UIImage(systemName: expandSymbol, withConfiguration: symConfig), for: .normal)

        let btnSize: CGFloat = min(40, max(32, gutter.width - 12))
        let spacing: CGFloat = 14
        let totalH = btnSize * 2 + spacing
        let startY = max(6, (gutter.height - totalH) * 0.5)
        let bx = (gutter.width - btnSize) * 0.5
        oneHandedExpandButton.frame = CGRect(x: bx, y: startY, width: btnSize, height: btnSize)
        oneHandedFlipButton.frame = CGRect(x: bx, y: startY + btnSize + spacing, width: btnSize, height: btnSize)
    }

    @objc private func expandOneHandedTapped() {
        playFunctionHaptic(.light)
        KeyboardBridge.shared.updateSettings { $0.handedness = .standard }
        syncSettings()
        refreshLayoutAndPlane()
    }

    @objc private func flipOneHandedSideTapped() {
        playFunctionHaptic(.light)
        let nextSide: KeyboardHandedness = dictation.settings.handedness == .left ? .right : .left
        KeyboardBridge.shared.updateSettings { $0.handedness = nextSide }
        syncSettings()
        refreshLayoutAndPlane()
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
            showsCommaPeriodKeys: dictation.settings.commaPeriodKeysEnabled,
            keyboardType: keyboardType,
            handedness: dictation.settings.handedness
        )
        keyPlaneView.refreshKeys()
        setNeedsLayout()
    }

    private func setRecordingTakeover(_ recording: Bool) {
        isShowingRecordingUI = recording
        let animated = window != nil
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let travels = animated && !reduceMotion

        if recording {
            keyPlaneView.cancelAllTouches()
            recordingStripView.frame = keyPlaneView.layout.stripFrame
            recordingStripView.isHidden = false
            recordingStripView.layoutIfNeeded()
            stripView.layoutIfNeeded()

            if !travels {
                endStripRevealMasks()
                recordingStripView.setControls(shown: true)
                let duration = animated ? StripMotion.reducedFade : 0
                if duration == 0 {
                    recordingStripView.alpha = 1
                    stripView.alpha = 0
                    if !stripView.isVoiceTracking { stripView.isHidden = true }
                } else {
                    UIView.animate(springDuration: duration, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                        self.recordingStripView.alpha = 1
                        self.stripView.alpha = 0
                    } completion: { _ in
                        if self.isShowingRecordingUI && !self.stripView.isVoiceTracking {
                            self.stripView.isHidden = true
                        }
                    }
                }
                return
            }

            recordingStripView.alpha = 1
            stripView.alpha = 1
            let fresh = beginStripRevealMasks()
            if fresh {
                UIView.performWithoutAnimation {
                    self.recordingStripView.setControls(shown: false)
                    self.stripView.setVoiceButtonTucked(false)
                }
            }
            UIView.animate(springDuration: StripMotion.grow, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.placeStripRevealMasks(open: true)
            } completion: { _ in
                guard self.isShowingRecordingUI else { return }
                if !self.stripView.isVoiceTracking {
                    self.stripView.isHidden = true
                }
            }
            UIView.animate(springDuration: StripMotion.settle, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.recordingStripView.setControls(shown: true)
            }
            UIView.animate(springDuration: StripMotion.settleExit, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.stripView.setVoiceButtonTucked(true)
            } completion: { _ in
                if self.isShowingRecordingUI {
                    self.stripView.hideVoiceButtonIfNotTracking()
                }
            }
        } else {
            removeLiveDictationOverlay(animated: true)
            stripView.isHidden = false

            let finishStrip = { [weak self] in
                guard let self, !self.isShowingRecordingUI else { return }
                self.endStripRevealMasks()
                self.recordingStripView.isHidden = true
                self.recordingStripView.alpha = 0
                self.stripView.setVoiceButtonTucked(false)
            }

            if !travels {
                endStripRevealMasks()
                let duration = animated ? StripMotion.reducedFade : 0
                if duration == 0 {
                    stripView.alpha = 1
                    finishStrip()
                } else {
                    UIView.animate(springDuration: duration, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                        self.stripView.alpha = 1
                        self.recordingStripView.alpha = 0
                    } completion: { _ in
                        finishStrip()
                    }
                }
                return
            }

            stripView.alpha = 1
            recordingStripView.alpha = 1
            let fresh = beginStripRevealMasks()
            if fresh {
                UIView.performWithoutAnimation {
                    self.placeStripRevealMasks(open: true)
                    self.stripView.setVoiceButtonTucked(true)
                }
            }
            UIView.animate(springDuration: StripMotion.shrink, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.placeStripRevealMasks(open: false)
            } completion: { _ in
                finishStrip()
            }
            UIView.animate(springDuration: StripMotion.settleExit, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.recordingStripView.setControls(shown: false)
            }
            UIView.animate(springDuration: StripMotion.settle, bounce: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.stripView.setVoiceButtonTucked(false)
            }
        }
    }

    private func beginStripRevealMasks() -> Bool {
        if wordsRevealMask != nil && recordingStripView.dotsMask != nil {
            return false
        }
        let wordsMask = StripRevealMask(opaqueAfter: false)
        wordsMask.frame = stripView.bounds
        let dotsMask = StripRevealMask(opaqueAfter: true)
        dotsMask.frame = recordingStripView.wellFrame
        stripView.mask = wordsMask
        wordsRevealMask = wordsMask
        recordingStripView.dotsMask = dotsMask
        UIView.performWithoutAnimation {
            self.placeStripRevealMasks(open: false)
        }
        return true
    }

    private func endStripRevealMasks() {
        stripView.mask = nil
        wordsRevealMask = nil
        recordingStripView.dotsMask = nil
    }

    private func placeStripRevealMasks(open: Bool) {
        let wellInRoot = convert(recordingStripView.wellFrame, from: recordingStripView)
        let stripInRoot = stripView.frame
        let feather = StripRevealMask.feather
        let band: CGFloat = open
            ? min(wellInRoot.minX, stripInRoot.minX) - feather
            : max(wellInRoot.maxX, stripInRoot.maxX)
        wordsRevealMask?.frame = stripView.bounds
        recordingStripView.dotsMask?.frame = CGRect(origin: .zero, size: recordingStripView.wellFrame.size)
        wordsRevealMask?.place(bandStart: band - stripInRoot.minX)
        recordingStripView.dotsMask?.place(bandStart: band - wellInRoot.minX)
    }

    private func syncLiveDictationOverlay(placeholder: String) {
        let overlay: LiveDictationOverlayView
        if let existing = liveDictationOverlay {
            overlay = existing
        } else {
            let created = LiveDictationOverlayView()
            created.palette = palette
            created.onFinish = { [weak self] in
                guard let self else { return }
                self.playFunctionHaptic(.medium)
                self.dictation.finishDictation()
            }
            insertSubview(created, aboveSubview: oneHandedGutterView)
            liveDictationOverlay = created
            layoutLiveDictationOverlay(
                built: keyPlaneView.layout,
                isCompact: traitCollection.verticalSizeClass == .compact || bounds.height < 230
            )
            created.layoutIfNeeded()

            if window != nil {
                let moves = !UIAccessibility.isReduceMotionEnabled
                created.alpha = 0
                created.transform = moves ? CGAffineTransform(translationX: 0, y: LiveWordsMotion.travel) : .identity
                UIView.animate(
                    springDuration: moves ? LiveWordsMotion.wordsIn : LiveWordsMotion.reducedChange,
                    bounce: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    created.alpha = 1
                    created.transform = .identity
                }
                UIView.animate(
                    springDuration: moves ? LiveWordsMotion.keysOut : LiveWordsMotion.reducedChange,
                    bounce: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    self.keyPlaneView.alpha = 0
                    self.oneHandedGutterView.alpha = 0
                }
            } else {
                keyPlaneView.alpha = 0
                oneHandedGutterView.alpha = 0
            }
            overlay = created
        }

        let transcript = LiveWordsTranscript(
            settled: dictation.liveSettledText,
            tentative: dictation.liveVolatileText
        )
        overlay.show(transcript, placeholder: placeholder)
    }

    private func removeLiveDictationOverlay(animated: Bool) {
        guard let overlay = liveDictationOverlay else {
            keyPlaneView.alpha = 1
            oneHandedGutterView.alpha = 1
            return
        }
        liveDictationOverlay = nil
        overlay.isUserInteractionEnabled = false

        guard animated && window != nil else {
            keyPlaneView.alpha = 1
            oneHandedGutterView.alpha = 1
            overlay.removeFromSuperview()
            return
        }

        let moves = !UIAccessibility.isReduceMotionEnabled
        UIView.animate(
            springDuration: moves ? LiveWordsMotion.wordsOut : LiveWordsMotion.reducedChange,
            bounce: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            overlay.alpha = 0
            if moves {
                overlay.transform = CGAffineTransform(translationX: 0, y: -LiveWordsMotion.travel)
            }
        } completion: { _ in
            overlay.removeFromSuperview()
        }
        UIView.animate(
            springDuration: moves ? LiveWordsMotion.keysIn : LiveWordsMotion.reducedChange,
            bounce: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.keyPlaneView.alpha = 1
            self.oneHandedGutterView.alpha = 1
        }
    }

    private func layoutLiveDictationOverlay(built: KeyboardPlaneLayout, isCompact: Bool) {
        guard let overlay = liveDictationOverlay else { return }
        let overlayY = built.stripFrame.maxY
        let overlayFrame = CGRect(
            x: 0,
            y: overlayY,
            width: bounds.width,
            height: max(0, bounds.height - overlayY)
        )
        overlay.frame = overlayFrame
        overlay.isCompactHeight = isCompact

        var bottomInset: CGFloat = isCompact ? 8 : 12
        if let globeKey = built.key(for: .globe), needsInputModeSwitchKey {
            let mapped = globeKey.frame.offsetBy(dx: 0, dy: -overlayFrame.minY)
            overlay.globeFrame = mapped
            overlay.globeRadius = built.cornerRadius
            bottomInset = max(bottomInset, overlayFrame.height - mapped.minY + 4)
        } else {
            overlay.globeFrame = nil
        }

        let hInset: CGFloat = isCompact ? 14 : 18
        overlay.textInsets = UIEdgeInsets(top: isCompact ? 6 : 12, left: hInset, bottom: bottomInset, right: hInset)
    }

    // MARK: - KeyboardKeyPlaneDelegate

    var currentModel: FullKeyboardModel { model }
    var currentReturnKeyType: UIReturnKeyType { returnKeyType }
    var currentKeyboardType: UIKeyboardType { keyboardType }
    var isReturnEnabled: Bool { !enablesReturnKeyAutomatically || hasDocumentText }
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

    func keyPlaneSwipeContext() -> (personalOffsets: [Character: CGVector], preferredWords: Set<String>, bigramFollowers: [String]) {
        guard dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible else {
            return ([:], [], [])
        }
        adaptiveTouch.sync(layout: keyPlaneView.layout)
        let offsets = adaptiveTouch.offsets(for: keyPlaneView.layout)
        let preferred = Set(typingLearning.topPersonalWords(minCount: 2, limit: 200))
        var followers: [String] = []
        if let before = textProxyProvider().documentContextBeforeInput,
           let prev = AutocorrectEngine.previousCompletedWord(in: before) {
            followers = typingLearning.nextWords(after: prev, limit: 3)
            for fb in AutocorrectEngine.fallbackBigrams(after: prev) where !followers.contains(fb) {
                followers.append(fb)
                if followers.count >= 3 { break }
            }
        }
        return (offsets, preferred, followers)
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
        let hadAutoSpace = lastInsertionAppendedAutoSpace
        lastInsertionAppendedAutoSpace = false
        lastDoubleSpacePeriodAnchor = nil
        KeyboardStatsStore.shared.recordCharacter()

        let charText = event.text
        let eatAutoSpacePunct: Set<String> = [".", ",", "!", "?", ";", ":"]
        let closingPunct: Set<String> = [".", ",", "!", "?", ";", ":", ")", "]"]
        if closingPunct.contains(charText) {
            if hadAutoSpace, eatAutoSpacePunct.contains(charText) {
                let before = textProxyProvider().documentContextBeforeInput ?? ""
                if before.hasSuffix(" "),
                   before.count >= 2,
                   let prev = before.dropLast().last,
                   !prev.isWhitespace && !prev.isNewline {
                    textProxyProvider().deleteBackward()
                }
            }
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

    func keyPlaneBeginShiftHold() {
        clearSwipeUndoState()
        var next = model
        next.beginShiftHold()
        model = next
        onModelChanged?(next)
    }

    func keyPlaneCommitShiftTap() {
        clearSwipeUndoState()
        var next = model
        next.commitShiftTap(now: Date().timeIntervalSince1970)
        model = next
        onModelChanged?(next)
    }

    func keyPlaneRestoreShift(_ shift: KeyboardShiftState) {
        var next = model
        next.setShift(shift)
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

    func keyPlaneBeginModifierPage(_ page: KeyboardPage) {
        clearSwipeUndoState()
        var next = model
        next.selectPage(page)
        model = next
        onModelChanged?(next)
    }

    func keyPlaneRestoreModifierPage(_ page: KeyboardPage) {
        var next = model
        next.selectPage(page)
        next.syncShiftToContext(beforeCursor: textProxyProvider().documentContextBeforeInput)
        model = next
        onModelChanged?(next)
    }

    func keyPlaneDidTapSpace() {
        clearSwipeUndoState()
        lastInsertionAppendedAutoSpace = false
        lastDoubleSpacePeriodAnchor = nil
        dictation.clearUndo()
        commitCurrentWordOnBoundary(triggerChar: " ")
        onSpace?()
        refreshSuggestions()
    }

    func keyPlaneDidTapReturn() {
        clearSwipeUndoState()
        lastInsertionAppendedAutoSpace = false
        lastDoubleSpacePeriodAnchor = nil
        dictation.clearUndo()
        commitCurrentWordOnBoundary(triggerChar: "\n")
        onReturn?()
        refreshSuggestions()
    }

    func keyPlaneDidDeleteBackward(fromHoldRepeat: Bool) {
        if !fromHoldRepeat,
           let anchor = lastDoubleSpacePeriodAnchor,
           let before = textProxyProvider().documentContextBeforeInput,
           before == anchor,
           before.hasSuffix(". ") {
            lastDoubleSpacePeriodAnchor = nil
            lastInsertionAppendedAutoSpace = false
            textProxyProvider().deleteBackward()
            textProxyProvider().deleteBackward()
            textProxyProvider().insertText(" ")
            var next = model
            next.syncShiftToContext(beforeCursor: textProxyProvider().documentContextBeforeInput)
            model = next
            onModelChanged?(next)
            refreshSuggestions()
            return
        }
        lastDoubleSpacePeriodAnchor = nil
        lastInsertionAppendedAutoSpace = false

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
        lastInsertionAppendedAutoSpace = false
        lastDoubleSpacePeriodAnchor = nil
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
        lastInsertionAppendedAutoSpace = false
        lastDoubleSpacePeriodAnchor = nil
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
        if dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible {
            typingLearning.recordCommittedWord(formattedTop, previousWord: previousCommittedWord)
            previousCommittedWord = formattedTop
        }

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
            let oldWord = prevSwiped.trimmingCharacters(in: .whitespaces)
            for _ in 0..<prevSwiped.count {
                proxy.deleteBackward()
            }
            let replacement = (hadLeadingSpace ? " " : "") + suggestion.replacement
            proxy.insertText(replacement)
            if dictation.settings.adaptiveTypingEnabled && isLearningFieldEligible,
               !oldWord.isEmpty,
               oldWord.caseInsensitiveCompare(suggestion.replacement) != .orderedSame {
                typingLearning.recordCorrection(kind: .picked, typed: oldWord, final: suggestion.replacement)
                typingLearning.recordCommittedWord(suggestion.replacement, previousWord: previousCommittedWord)
                previousCommittedWord = suggestion.replacement
            }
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
            lastInsertionAppendedAutoSpace = true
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
            lastInsertionAppendedAutoSpace = true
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
            lastInsertionAppendedAutoSpace = true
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
