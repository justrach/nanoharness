// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Top 44 pt suggestion / undo / banner bar with a single trailing voice dictation control.
@MainActor
final class KeyboardStripView: UIView {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet {
            if palette != oldValue {
                applyPalette()
            }
        }
    }

    var onSelectSuggestion: ((Int, KeyboardSuggestion) -> Void)?
    var onTapUndo: (() -> Void)?
    var onTapBanner: (() -> Void)?
    var onDismissBanner: (() -> Void)?
    var onVoicePress: (() -> Void)?
    var onVoicePressAbandoned: (() -> Void)?
    var onVoiceTap: (() -> Void)?
    var onVoiceHold: (() -> Void)?
    var onVoiceHoldRelease: (() -> Void)?
    var onVoiceMenuOpen: ((CGRect, CGPoint) -> Void)?
    var onVoiceMenuDrag: ((CGPoint) -> Void)?
    var onVoiceMenuRelease: ((CGPoint) -> Void)?
    var onSelectionAction: ((TrackpadSelectionAction) -> Void)?

    private var suggestions: [KeyboardSuggestion] = []
    private var showsUndoChip = false
    private var bannerText: String?
    private var bannerIsActionable = false
    private var selectionPresentation: TrackpadSelectionPresentation?

    private let suggestionButtons: [UIButton] = (0..<3).map { _ in UIButton(type: .system) }
    private let dividers: [UIView] = [UIView(), UIView()]
    private let undoButton = UIButton(type: .system)
    private let bannerButton = UIButton(type: .system)
    private let voiceButton = VoiceTriggerKeyView()

    private let selectionContainer = UIView()
    private let selectionPreviewLabel = UILabel()
    private let selectionActionsStack = UIStackView()
    private let copyActionButton = UIButton(type: .system)
    private let cutActionButton = UIButton(type: .system)
    private let deleteActionButton = UIButton(type: .system)
    private let cancelActionButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        setupViews()
        applyPalette()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var voiceButtonFrame: CGRect { voiceButton.frame }
    var isVoiceTracking: Bool { voiceButton.isTracking }

    func setVoiceButtonTucked(_ tucked: Bool) {
        let moves = !UIAccessibility.isReduceMotionEnabled
        let s = StripMotion.controlScale
        if tucked {
            voiceButton.alpha = 0
            voiceButton.transform = moves ? CGAffineTransform(scaleX: s, y: s) : .identity
        } else {
            voiceButton.isHidden = false
            voiceButton.alpha = 1
            voiceButton.transform = .identity
        }
    }

    func hideVoiceButtonIfNotTracking() {
        if !voiceButton.isTracking {
            voiceButton.isHidden = true
        }
    }

    func configure(
        suggestions: [KeyboardSuggestion],
        showsUndo: Bool,
        bannerMessage: String?,
        bannerActionable: Bool,
        isWarmReady: Bool,
        translateEnabled: Bool,
        translateTargetCode: String
    ) {
        let nextSuggestions = Array(suggestions.prefix(3))
        let nextCode = translateEnabled
            ? TranslationTarget.find(code: translateTargetCode).shortCode
            : nil
        if self.suggestions == nextSuggestions,
           showsUndoChip == showsUndo,
           bannerText == bannerMessage,
           bannerIsActionable == bannerActionable,
           voiceButton.isWarm == isWarmReady,
           voiceButton.translatingTargetShortCode == nextCode {
            return
        }
        self.suggestions = nextSuggestions
        self.showsUndoChip = showsUndo
        self.bannerText = bannerMessage
        self.bannerIsActionable = bannerActionable

        voiceButton.isWarm = isWarmReady
        voiceButton.translatingTargetShortCode = nextCode

        updateSuggestionButtons()
        setNeedsLayout()
    }

    func setSelectionPresentation(_ presentation: TrackpadSelectionPresentation?) {
        selectionPresentation = presentation
        updateSelectionViews()
        updateSuggestionButtons()
        setNeedsLayout()
    }

    // MARK: - Setup

    private func setupViews() {
        for (idx, btn) in suggestionButtons.enumerated() {
            btn.tag = idx
            var cfg = UIButton.Configuration.plain()
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 6, bottom: 5, trailing: 6)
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

        voiceButton.onPress = { [weak self] in self?.onVoicePress?() }
        voiceButton.onPressAbandoned = { [weak self] in self?.onVoicePressAbandoned?() }
        voiceButton.onTap = { [weak self] in self?.onVoiceTap?() }
        voiceButton.onHold = { [weak self] in self?.onVoiceHold?() }
        voiceButton.onHoldRelease = { [weak self] in self?.onVoiceHoldRelease?() }
        voiceButton.onMenuOpen = { [weak self] localPoint in
            guard let self else { return }
            let mapped = self.convert(localPoint, from: self.voiceButton)
            self.onVoiceMenuOpen?(self.voiceButton.frame, mapped)
        }
        voiceButton.onMenuDrag = { [weak self] localPoint in
            guard let self else { return }
            self.onVoiceMenuDrag?(self.convert(localPoint, from: self.voiceButton))
        }
        voiceButton.onMenuRelease = { [weak self] localPoint in
            guard let self else { return }
            self.onVoiceMenuRelease?(self.convert(localPoint, from: self.voiceButton))
        }
        addSubview(voiceButton)

        selectionContainer.isHidden = true
        addSubview(selectionContainer)

        selectionPreviewLabel.lineBreakMode = .byTruncatingMiddle
        selectionPreviewLabel.textAlignment = .center
        selectionPreviewLabel.isHidden = true
        selectionContainer.addSubview(selectionPreviewLabel)

        selectionActionsStack.axis = .horizontal
        selectionActionsStack.spacing = 6
        selectionActionsStack.distribution = .fillEqually
        selectionActionsStack.isHidden = true
        configureSelectionActionButton(copyActionButton, title: "Copy", action: #selector(copySelectionTapped))
        configureSelectionActionButton(cutActionButton, title: "Cut", action: #selector(cutSelectionTapped))
        configureSelectionActionButton(deleteActionButton, title: "Delete", action: #selector(deleteSelectionTapped))
        configureSelectionActionButton(cancelActionButton, title: "Cancel", action: #selector(cancelSelectionTapped))
        selectionContainer.addSubview(selectionActionsStack)
    }

    private func configureSelectionActionButton(_ button: UIButton, title: String, action: Selector) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
        cfg.titleLineBreakMode = .byClipping
        button.configuration = cfg
        button.addTarget(self, action: action, for: .touchUpInside)
        selectionActionsStack.addArrangedSubview(button)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let sidePad: CGFloat = 8

        let voiceW: CGFloat = 38
        let voiceH: CGFloat = 34
        let voiceRect = CGRect(x: bounds.width - sidePad - voiceW, y: (h - voiceH) * 0.5, width: voiceW, height: voiceH)
        voiceButton.frame = voiceRect

        let leftAreaMaxX = voiceRect.minX - 6
        let leftRect = CGRect(x: sidePad, y: 4, width: max(40, leftAreaMaxX - sidePad), height: h - 8)

        undoButton.sizeToFit()
        let undoW = min(leftRect.width * 0.42, max(72, undoButton.bounds.width))
        undoButton.frame = CGRect(x: leftRect.minX, y: leftRect.midY - 15, width: undoW, height: 30)

        bannerButton.frame = CGRect(x: leftRect.minX, y: leftRect.midY - 15, width: leftRect.width, height: 30)
        selectionContainer.frame = leftRect
        selectionPreviewLabel.frame = selectionContainer.bounds
        selectionActionsStack.frame = CGRect(x: 0, y: (leftRect.height - 30) * 0.5, width: leftRect.width, height: 30)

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

        // Hide dividers immediately flanking a highlighted pill.
        let divH: CGFloat = 18
        let divY = (h - divH) * 0.5
        for idx in 0..<2 {
            let leftIsPill = idx < suggestions.count && suggestions[idx].willAutoReplace
            let rightIsPill = (idx + 1) < suggestions.count && suggestions[idx + 1].willAutoReplace
            let visible = selectionPresentation == nil
                && bannerText == nil
                && idx < (activeSlots - 1)
                && suggestions.count > idx + 1
                && !leftIsPill
                && !rightIsPill
            dividers[idx].isHidden = !visible
            let x = suggestionsRect.minX + CGFloat(idx + 1) * slotW
            dividers[idx].frame = CGRect(x: x, y: divY, width: 1 / max(1, traitCollection.displayScale), height: divH)
        }
    }

    private func applyPalette() {
        dividers.forEach { $0.backgroundColor = palette.stripDivider }
        voiceButton.palette = palette
        undoButton.configuration?.baseBackgroundColor = palette.chipFill
        undoButton.configuration?.baseForegroundColor = palette.stripPillText
        updateSelectionViews()
        updateSuggestionButtons()
    }

    private func updateSelectionViews() {
        guard let selectionPresentation else {
            selectionContainer.isHidden = true
            selectionPreviewLabel.isHidden = true
            selectionActionsStack.isHidden = true
            return
        }
        selectionContainer.isHidden = false
        switch selectionPresentation.phase {
        case .selecting:
            selectionPreviewLabel.isHidden = false
            selectionActionsStack.isHidden = true
            if selectionPresentation.selected.isEmpty {
                selectionPreviewLabel.attributedText = NSAttributedString(
                    string: "Slide thumbs to select",
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 13.5, weight: .medium),
                        .foregroundColor: palette.stripMutedText,
                    ]
                )
            } else {
                let text = NSMutableAttributedString()
                let font = UIFont.systemFont(ofSize: 14, weight: .regular)
                let muted: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: palette.stripMutedText,
                ]
                let selectedAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 14, weight: .semibold),
                    .foregroundColor: UIColor.white,
                    .backgroundColor: palette.actionFill,
                ]
                text.append(NSAttributedString(string: selectionPresentation.before, attributes: muted))
                text.append(NSAttributedString(string: selectionPresentation.selected, attributes: selectedAttrs))
                text.append(NSAttributedString(string: selectionPresentation.after, attributes: muted))
                selectionPreviewLabel.attributedText = text
            }

        case .actions:
            selectionPreviewLabel.isHidden = true
            selectionActionsStack.isHidden = false
            let standardBtns = [copyActionButton, cutActionButton, cancelActionButton]
            for btn in standardBtns {
                btn.configuration?.baseBackgroundColor = palette.stripPillFill
                btn.configuration?.baseForegroundColor = palette.stripPillText
                btn.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
                    return out
                }
            }
            deleteActionButton.configuration?.baseBackgroundColor = palette.recordingRed.withAlphaComponent(0.16)
            deleteActionButton.configuration?.baseForegroundColor = palette.recordingRed
            deleteActionButton.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
                return out
            }
        }
    }

    private func updateSuggestionButtons() {
        let hasSelection = selectionPresentation != nil
        undoButton.isHidden = hasSelection || !showsUndoChip || bannerText != nil
        bannerButton.isHidden = hasSelection || bannerText == nil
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

        let showSuggestions = !hasSelection && bannerText == nil
        let maxButtons = showsUndoChip ? 2 : 3
        for idx in 0..<3 {
            let btn = suggestionButtons[idx]
            guard showSuggestions, idx < maxButtons, idx < suggestions.count else {
                btn.isHidden = true
                continue
            }
            let item = suggestions[idx]
            btn.isHidden = item.displayText.isEmpty
            let isEmoji = item.kind == .emoji
            let isPill = !isEmoji && (item.willAutoReplace || item.kind == .revert)
            let textColor = isPill ? palette.stripPillText : palette.stripText
            let fontSize: CGFloat = isEmoji ? 20 : 15.5
            let weight: UIFont.Weight = isPill ? .semibold : .regular

            var cfg = btn.configuration ?? UIButton.Configuration.plain()
            cfg.title = item.displayText
            cfg.baseForegroundColor = textColor
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: fontSize, weight: weight)
                out.foregroundColor = textColor
                return out
            }
            btn.configuration = cfg
            btn.backgroundColor = isPill ? palette.stripPillFill : .clear
        }
    }

    @objc private func suggestionTapped(_ sender: UIButton) {
        let idx = sender.tag
        guard idx < suggestions.count else { return }
        onSelectSuggestion?(idx, suggestions[idx])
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

    @objc private func copySelectionTapped() { onSelectionAction?(.copy) }
    @objc private func cutSelectionTapped() { onSelectionAction?(.cut) }
    @objc private func deleteSelectionTapped() { onSelectionAction?(.delete) }
    @objc private func cancelSelectionTapped() { onSelectionAction?(.cancel) }
}
