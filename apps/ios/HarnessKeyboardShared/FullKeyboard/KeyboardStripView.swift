// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Top 44 pt suggestion, undo, translation-target, and Hex dictation bar.
@MainActor
final class KeyboardStripView: UIView {
    struct SuggestionSlot: Equatable {
        let text: String
        let isHighlighted: Bool
    }

    var palette = FullKeyboardPalette(isDark: false) {
        didSet {
            if palette != oldValue {
                applyPalette()
            }
        }
    }

    var onSelectSuggestion: ((Int, String) -> Void)?
    var onTapUndo: (() -> Void)?
    var onTapBanner: (() -> Void)?
    var onDismissBanner: (() -> Void)?
    var onToggleTranslate: (() -> Void)?
    var onSelectTranslateTarget: ((String) -> Void)?
    var onMicTap: (() -> Void)?
    var onMicHoldStart: (() -> Void)?
    var onMicHoldEnd: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private var slots: [SuggestionSlot] = []
    private var showsUndoChip = false
    private var bannerText: String?
    private var bannerIsActionable = false
    private var isWarmReady = false
    private var translateEnabled = false
    private var translateTarget = TranslationTarget.find(code: "es")
    private var showingLanguagePicker = false

    private let suggestionButtons: [UIButton] = (0..<3).map { _ in UIButton(type: .system) }
    private let dividers: [UIView] = [UIView(), UIView()]
    private let undoButton = UIButton(type: .system)
    private let bannerButton = UIButton(type: .system)
    private let translateButton = UIButton(type: .system)
    private let micButton = DictationTriggerButton()
    private let warmDot = UIView()
    private let languagePickerScroll = UIScrollView()
    private let languagePickerStack = UIStackView()

    private var holdTranslateGesture: UILongPressGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        setupViews()
        applyPalette()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(
        suggestions: [SuggestionSlot],
        showsUndo: Bool,
        bannerMessage: String?,
        bannerActionable: Bool,
        isWarmReady: Bool,
        translateEnabled: Bool,
        translateTargetCode: String
    ) {
        self.slots = Array(suggestions.prefix(3))
        self.showsUndoChip = showsUndo
        self.bannerText = bannerMessage
        self.bannerIsActionable = bannerActionable
        self.isWarmReady = isWarmReady
        self.translateEnabled = translateEnabled
        self.translateTarget = TranslationTarget.find(code: translateTargetCode)

        updateSuggestionButtons()
        updateTranslateButton()
        updateMicButton()
        setNeedsLayout()
    }

    func dismissLanguagePicker() {
        guard showingLanguagePicker else { return }
        showingLanguagePicker = false
        languagePickerScroll.isHidden = true
        updateContentVisibility()
    }

    // MARK: - Setup

    private func setupViews() {
        for (idx, btn) in suggestionButtons.enumerated() {
            btn.tag = idx
            var cfg = UIButton.Configuration.plain()
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 8)
            cfg.titleLineBreakMode = .byTruncatingMiddle
            btn.configuration = cfg
            btn.layer.cornerRadius = 8
            btn.layer.cornerCurve = .continuous
            btn.addTarget(self, action: #selector(suggestionTapped(_:)), for: .touchUpInside)
            addSubview(btn)
        }

        for div in dividers {
            div.isUserInteractionEnabled = false
            addSubview(div)
        }

        var undoConfig = UIButton.Configuration.filled()
        undoConfig.title = "Undo"
        undoConfig.image = UIImage(systemName: "arrow.uturn.backward")
        undoConfig.imagePadding = 4
        undoConfig.cornerStyle = .capsule
        undoConfig.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        undoButton.configuration = undoConfig
        undoButton.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        undoButton.isHidden = true
        addSubview(undoButton)

        var bannerCfg = UIButton.Configuration.plain()
        bannerCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        bannerCfg.titleLineBreakMode = .byTruncatingTail
        bannerButton.configuration = bannerCfg
        bannerButton.layer.cornerRadius = 14
        bannerButton.layer.cornerCurve = .continuous
        bannerButton.addTarget(self, action: #selector(bannerTapped), for: .touchUpInside)
        bannerButton.isHidden = true
        addSubview(bannerButton)

        var transCfg = UIButton.Configuration.plain()
        transCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 9)
        transCfg.imagePadding = 4
        translateButton.configuration = transCfg
        translateButton.layer.cornerRadius = 15
        translateButton.layer.cornerCurve = .continuous
        translateButton.addTarget(self, action: #selector(translateTapped), for: .touchUpInside)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(translateLongPressed(_:)))
        hold.minimumPressDuration = 0.32
        translateButton.addGestureRecognizer(hold)
        holdTranslateGesture = hold
        addSubview(translateButton)

        micButton.onTap = { [weak self] in self?.onMicTap?() }
        micButton.onHoldStart = { [weak self] in self?.onMicHoldStart?() }
        micButton.onHoldEnd = { [weak self] in self?.onMicHoldEnd?() }
        addSubview(micButton)

        warmDot.isUserInteractionEnabled = false
        warmDot.layer.cornerRadius = 3.5
        micButton.addSubview(warmDot)

        languagePickerScroll.showsHorizontalScrollIndicator = false
        languagePickerScroll.isHidden = true
        languagePickerStack.axis = .horizontal
        languagePickerStack.spacing = 6
        languagePickerStack.alignment = .center
        languagePickerScroll.addSubview(languagePickerStack)
        addSubview(languagePickerScroll)

        buildLanguagePickerPills()
    }

    private func buildLanguagePickerPills() {
        languagePickerStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeBtn.addTarget(self, action: #selector(closeLanguagePickerTapped), for: .touchUpInside)
        languagePickerStack.addArrangedSubview(closeBtn)

        for target in TranslationTarget.all {
            let pill = UIButton(type: .system)
            var pillCfg = UIButton.Configuration.plain()
            pillCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
            pillCfg.title = target.shortCode
            pillCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 12, weight: .bold)
                return out
            }
            pill.configuration = pillCfg
            pill.layer.cornerRadius = 12
            pill.layer.cornerCurve = .continuous
            pill.accessibilityIdentifier = target.code
            pill.addTarget(self, action: #selector(languagePillTapped(_:)), for: .touchUpInside)
            languagePickerStack.addArrangedSubview(pill)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let sidePad: CGFloat = 8
        let rightControlsSpacing: CGFloat = 6

        languagePickerScroll.frame = bounds.insetBy(dx: sidePad, dy: 4)
        let stackSize = languagePickerStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        languagePickerStack.frame = CGRect(x: 0, y: 0, width: max(languagePickerScroll.bounds.width, stackSize.width), height: languagePickerScroll.bounds.height)
        languagePickerScroll.contentSize = languagePickerStack.frame.size

        let micWidth: CGFloat = 38
        let micHeight: CGFloat = 32
        let micRect = CGRect(x: bounds.width - sidePad - micWidth, y: (h - micHeight) * 0.5, width: micWidth, height: micHeight)
        micButton.frame = micRect
        warmDot.frame = CGRect(x: micWidth - 9, y: 4, width: 7, height: 7)

        let transSize = translateButton.sizeThatFits(CGSize(width: 96, height: 30))
        let transW = max(34, min(68, transSize.width))
        let transH: CGFloat = 30
        let transRect = CGRect(x: micRect.minX - rightControlsSpacing - transW, y: (h - transH) * 0.5, width: transW, height: transH)
        translateButton.frame = transRect

        let leftAreaMaxX = transRect.minX - 6
        let leftRect = CGRect(x: sidePad, y: 4, width: max(40, leftAreaMaxX - sidePad), height: h - 8)

        undoButton.sizeToFit()
        let undoW = min(leftRect.width * 0.45, max(72, undoButton.bounds.width))
        undoButton.frame = CGRect(x: leftRect.minX, y: leftRect.midY - 15, width: undoW, height: 30)

        bannerButton.frame = CGRect(x: leftRect.minX, y: leftRect.midY - 15, width: leftRect.width, height: 30)

        let suggestionsStartX = showsUndoChip ? (undoButton.frame.maxX + 6) : leftRect.minX
        let suggestionsRect = CGRect(
            x: suggestionsStartX,
            y: leftRect.minY,
            width: max(0, leftRect.maxX - suggestionsStartX),
            height: leftRect.height
        )

        let activeSlots = showsUndoChip ? 2 : 3
        let slotW = suggestionsRect.width / CGFloat(max(1, activeSlots))
        for idx in 0..<3 {
            let btn = suggestionButtons[idx]
            if idx < activeSlots {
                let bx = suggestionsRect.minX + CGFloat(idx) * slotW
                btn.frame = CGRect(x: bx + 2, y: suggestionsRect.minY + 1, width: max(0, slotW - 4), height: suggestionsRect.height - 2)
            } else {
                btn.frame = .zero
            }
        }

        let divH: CGFloat = 18
        let divY = (h - divH) * 0.5
        for idx in 0..<2 {
            let visible = !showingLanguagePicker && bannerText == nil && idx < (activeSlots - 1) && slots.count > idx + 1
            dividers[idx].isHidden = !visible
            let x = suggestionsRect.minX + CGFloat(idx + 1) * slotW
            dividers[idx].frame = CGRect(x: x, y: divY, width: 1 / max(1, traitCollection.displayScale), height: divH)
        }
    }

    private func applyPalette() {
        dividers.forEach { $0.backgroundColor = palette.stripDivider }
        updateSuggestionButtons()
        updateTranslateButton()
        updateMicButton()
        undoButton.configuration?.baseBackgroundColor = palette.chipFill
        undoButton.configuration?.baseForegroundColor = palette.stripPillText
        updateLanguagePickerColors()
    }

    private func updateSuggestionButtons() {
        updateContentVisibility()
        let showSuggestions = !showingLanguagePicker && bannerText == nil
        let maxButtons = showsUndoChip ? 2 : 3
        for idx in 0..<3 {
            let btn = suggestionButtons[idx]
            guard showSuggestions, idx < maxButtons, idx < slots.count else {
                btn.isHidden = true
                continue
            }
            let slot = slots[idx]
            btn.isHidden = slot.text.isEmpty
            var cfg = btn.configuration ?? UIButton.Configuration.plain()
            cfg.title = slot.text
            let textColor = slot.isHighlighted ? palette.stripPillText : palette.stripText
            let weight: UIFont.Weight = slot.isHighlighted ? .semibold : .regular
            cfg.baseForegroundColor = textColor
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 15.5, weight: weight)
                out.foregroundColor = textColor
                return out
            }
            btn.configuration = cfg
            btn.backgroundColor = slot.isHighlighted ? palette.stripPillFill : .clear
        }
    }

    private func updateContentVisibility() {
        languagePickerScroll.isHidden = !showingLanguagePicker
        translateButton.isHidden = showingLanguagePicker
        micButton.isHidden = showingLanguagePicker
        undoButton.isHidden = showingLanguagePicker || !showsUndoChip || bannerText != nil
        bannerButton.isHidden = showingLanguagePicker || bannerText == nil
        if let bannerText {
            var cfg = bannerButton.configuration ?? UIButton.Configuration.plain()
            let textColor = bannerIsActionable ? palette.warmCore : palette.stripText
            cfg.title = bannerText
            cfg.baseForegroundColor = textColor
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
                out.foregroundColor = textColor
                return out
            }
            bannerButton.configuration = cfg
            bannerButton.backgroundColor = bannerIsActionable ? palette.warmCore.withAlphaComponent(0.18) : palette.chipFill
        }
        updateLanguagePickerColors()
    }

    private func updateLanguagePickerColors() {
        for (index, sub) in languagePickerStack.arrangedSubviews.enumerated() {
            guard let btn = sub as? UIButton else { continue }
            if index == 0 {
                btn.tintColor = palette.textMuted
            } else {
                let isSelected = btn.accessibilityIdentifier == translateTarget.code && translateEnabled
                let textColor: UIColor = isSelected ? .white : palette.textBase
                var cfg = btn.configuration ?? UIButton.Configuration.plain()
                cfg.baseForegroundColor = textColor
                cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = UIFont.systemFont(ofSize: 12, weight: .bold)
                    out.foregroundColor = textColor
                    return out
                }
                btn.configuration = cfg
                btn.backgroundColor = isSelected ? palette.actionFill : palette.chipFill
            }
        }
    }

    private func updateTranslateButton() {
        let iconConfig = UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
        var cfg = translateButton.configuration ?? UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: "translate", withConfiguration: iconConfig)
        cfg.imagePadding = translateEnabled ? 4 : 0
        if translateEnabled {
            cfg.title = translateTarget.shortCode
            cfg.baseForegroundColor = .white
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
                return out
            }
            translateButton.configuration = cfg
            translateButton.backgroundColor = palette.actionFill
            translateButton.tintColor = .white
        } else {
            cfg.title = nil
            cfg.baseForegroundColor = palette.stripMutedText
            translateButton.configuration = cfg
            translateButton.backgroundColor = palette.chipFill
            translateButton.tintColor = palette.stripMutedText
        }
    }

    private func updateMicButton() {
        micButton.palette = palette
        micButton.isWarmReady = isWarmReady
        warmDot.isHidden = !isWarmReady
        warmDot.backgroundColor = palette.warmCore
    }

    // MARK: - Actions

    @objc private func suggestionTapped(_ sender: UIButton) {
        let idx = sender.tag
        guard idx < slots.count else { return }
        onSelectSuggestion?(idx, slots[idx].text)
    }

    @objc private func undoTapped() {
        onTapUndo?()
    }

    @objc private func bannerTapped() {
        if bannerIsActionable {
            onTapBanner?()
        } else {
            onDismissBanner?()
        }
    }

    @objc private func translateTapped() {
        onToggleTranslate?()
    }

    @objc private func translateLongPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showingLanguagePicker = true
        updateContentVisibility()
        setNeedsLayout()
    }

    @objc private func closeLanguagePickerTapped() {
        dismissLanguagePicker()
    }

    @objc private func languagePillTapped(_ sender: UIButton) {
        guard let code = sender.accessibilityIdentifier else { return }
        dismissLanguagePicker()
        onSelectTranslateTarget?(code)
    }
}

/// Tactile mic / Hex dictation control supporting both tap-to-toggle AND hold-to-talk.
@MainActor
private final class DictationTriggerButton: UIControl {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet { if palette != oldValue { setNeedsDisplay() } }
    }
    var isWarmReady = false {
        didSet { if isWarmReady != oldValue { setNeedsDisplay() } }
    }

    var onTap: (() -> Void)?
    var onHoldStart: (() -> Void)?
    var onHoldEnd: (() -> Void)?

    private var holdWork: DispatchWorkItem?
    private var didEnterHold = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityLabel = "Dictate with CodeGraff"
        accessibilityHint = "Tap to start dictation, or press and hold to talk"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { setNeedsDisplay() } }
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        didEnterHold = false
        isHighlighted = true
        holdWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isTracking else { return }
            self.didEnterHold = true
            self.onHoldStart?()
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        holdWork?.cancel()
        holdWork = nil
        isHighlighted = false
        if didEnterHold {
            onHoldEnd?()
        } else if let touch, bounds.insetBy(dx: -8, dy: -8).contains(touch.location(in: self)) {
            onTap?()
        }
    }

    override func cancelTracking(with event: UIEvent?) {
        holdWork?.cancel()
        holdWork = nil
        isHighlighted = false
        if didEnterHold {
            onHoldEnd?()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let pillRect = bounds
        let fill: UIColor = isHighlighted
            ? (isWarmReady ? palette.warmCore.withAlphaComponent(0.28) : palette.stripButtonPressedFill)
            : palette.chipFill
        ctx.fillKeycap(pillRect, fill: fill, radius: pillRect.height * 0.5)

        let config = UIImage.SymbolConfiguration(pointSize: 14.5, weight: .semibold)
        if let mic = UIImage(systemName: "mic.fill", withConfiguration: config)?
            .withTintColor(isWarmReady ? palette.warmCore : palette.textBase, renderingMode: .alwaysOriginal) {
            let size = mic.size
            mic.draw(in: CGRect(
                x: pillRect.midX - size.width * 0.5,
                y: pillRect.midY - size.height * 0.5,
                width: size.width,
                height: size.height
            ))
        }
    }
}
