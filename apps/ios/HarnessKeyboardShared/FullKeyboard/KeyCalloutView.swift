// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Floating iOS 26/27 key preview bubble above a pressed character key.
@MainActor
final class KeyCalloutView: UIView {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet { if palette != oldValue { setNeedsDisplay() } }
    }

    private(set) var balloon: KeyBalloonGeometry?
    private(set) var label: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(balloon: KeyBalloonGeometry, label: String) {
        self.balloon = balloon
        self.label = label
        self.frame = balloon.bubbleFrame.insetBy(dx: -8, dy: -8)
        self.isHidden = false
        setNeedsDisplay()
    }

    func dismiss() {
        balloon = nil
        label = ""
        isHidden = true
    }

    override func draw(_ rect: CGRect) {
        guard let balloon, let ctx = UIGraphicsGetCurrentContext() else { return }
        let bubbleRect = balloon.bubbleFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let cornerRadius = min(13, min(bubbleRect.width, bubbleRect.height) * 0.28)
        let path = UIBezierPath(roundedRect: bubbleRect, cornerRadius: cornerRadius).cgPath

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 7, color: palette.popupShadow.cgColor)
        ctx.addPath(path)
        ctx.setFillColor(palette.popupBubbleFill.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        if !palette.isDark {
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setStrokeColor(UIColor(white: 0, alpha: 0.08).cgColor)
            ctx.setLineWidth(0.5)
            ctx.strokePath()
            ctx.restoreGState()
        }

        let fontSize: CGFloat = label.count > 1 ? 26 : 36
        let font = UIFont.systemFont(ofSize: fontSize, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: palette.keyText,
        ]
        let nsLabel = label as NSString
        let textSize = nsLabel.size(withAttributes: attrs)
        let textRect = CGRect(
            x: bubbleRect.midX - textSize.width * 0.5,
            y: bubbleRect.midY - textSize.height * 0.5 - 1,
            width: textSize.width,
            height: textSize.height
        )
        nsLabel.draw(in: textRect, withAttributes: attrs)
    }
}
