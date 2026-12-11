import UIKit

/// Trailing voice dictation button in the suggestion strip:
/// - Touch down immediately pre-arms capture (`onPress`)
/// - Tap toggles dictation (`onTap`)
/// - Still hold activates push-to-talk (`onHold` / `onHoldRelease`)
/// - Sliding (`> 10 pt`) abandons arming and opens the style/translation/settings menu
@MainActor
final class VoiceTriggerKeyView: UIControl {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet { if palette != oldValue { setNeedsDisplay() } }
    }
    var isWarm = false {
        didSet { if isWarm != oldValue { setNeedsDisplay() } }
    }
    var translatingTargetShortCode: String? {
        didSet { if translatingTargetShortCode != oldValue { setNeedsDisplay() } }
    }

    var onPress: (() -> Void)?
    var onPressAbandoned: (() -> Void)?
    var onTap: (() -> Void)?
    var onHold: (() -> Void)?
    var onHoldRelease: (() -> Void)?
    var onMenuOpen: ((CGPoint) -> Void)?
    var onMenuDrag: ((CGPoint) -> Void)?
    var onMenuRelease: ((CGPoint) -> Void)?

    private var gesture = VoiceKeyGesture()
    private var holdWork: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "Dictate with CodeGraff"
        accessibilityHint = "Tap to dictate, hold to talk, or drag to change style and translation"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { setNeedsDisplay() } }
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        gesture.touchDown(at: touch.location(in: self))
        isHighlighted = true
        holdWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.handleHoldElapsed()
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + VoiceKeyGesture.holdDuration, execute: work)
        onPress?()
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let point = touch.location(in: self)
        switch gesture.touchMoved(to: point) {
        case .openMenu:
            holdWork?.cancel()
            holdWork = nil
            isHighlighted = false
            onPressAbandoned?()
            onMenuOpen?(point)
        case .dragMenu:
            onMenuDrag?(point)
        default:
            break
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        holdWork?.cancel()
        holdWork = nil
        isHighlighted = false
        switch gesture.touchUp() {
        case .releaseMenu:
            if let touch {
                onMenuRelease?(touch.location(in: self))
            }
        case .tap:
            onTap?()
        case .release:
            onHoldRelease?()
        default:
            break
        }
    }

    override func cancelTracking(with event: UIEvent?) {
        holdWork?.cancel()
        holdWork = nil
        isHighlighted = false
        if gesture.cancel() == .abandon {
            onPressAbandoned?()
        }
    }

    private func handleHoldElapsed() {
        holdWork = nil
        guard gesture.holdElapsed() == .hold else { return }
        isHighlighted = false
        onHold?()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let room = min(bounds.width, bounds.height)
        let capSize = max(28, room - 2)
        let capRect = CGRect(
            x: bounds.midX - capSize * 0.5,
            y: bounds.midY - capSize * 0.5,
            width: capSize,
            height: capSize
        )

        if isHighlighted {
            let fill = isWarm
                ? palette.warmCore.withAlphaComponent(palette.isDark ? 0.28 : 0.22)
                : palette.stripButtonPressedFill
            ctx.fillKeycap(capRect, fill: fill, radius: capSize * 0.5)
        }

        let markSize = min(26, max(20, capSize * 0.72))
        let markRect = CGRect(
            x: bounds.midX - markSize * 0.5,
            y: bounds.midY - markSize * 0.5,
            width: markSize,
            height: markSize
        )
        let symbolName = isWarm ? "waveform" : "mic.fill"
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        if let icon = UIImage(systemName: symbolName, withConfiguration: config)?
            .withTintColor(isWarm ? palette.warmCore : palette.textBase, renderingMode: .alwaysOriginal) {
            let scale = min(markRect.width / max(1, icon.size.width), markRect.height / max(1, icon.size.height))
            let drawW = icon.size.width * scale
            let drawH = icon.size.height * scale
            let drawRect = CGRect(
                x: bounds.midX - drawW * 0.5,
                y: bounds.midY - drawH * 0.5,
                width: drawW,
                height: drawH
            )
            icon.draw(in: drawRect)
        }

        if let code = translatingTargetShortCode, !code.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 8.5, weight: .bold),
                .foregroundColor: UIColor.white,
            ]
            let ns = code as NSString
            let textSize = ns.size(withAttributes: attrs)
            let badgeH: CGFloat = 12
            let badgeW = max(badgeH, ceil(textSize.width) + 6)
            let bx = min(bounds.width - badgeW - 1, markRect.maxX - badgeW * 0.45)
            let by = max(1, markRect.minY - 3)
            let badgeRect = CGRect(x: bx, y: by, width: badgeW, height: badgeH)
            ctx.fillKeycap(badgeRect, fill: palette.actionFill, radius: badgeH * 0.5)
            ns.draw(
                in: CGRect(
                    x: badgeRect.midX - textSize.width * 0.5,
                    y: badgeRect.midY - textSize.height * 0.5,
                    width: textSize.width,
                    height: textSize.height
                ),
                withAttributes: attrs
            )
        }
    }
}
