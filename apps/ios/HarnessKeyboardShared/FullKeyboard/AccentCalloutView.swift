// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Floating horizontal pill allowing users to slide and pick a diacritic or alternate symbol
/// when long-pressing a key.
@MainActor
final class AccentCalloutView: UIView {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet { if palette != oldValue { setNeedsDisplay() } }
    }

    private(set) var options: [String] = []
    private(set) var selectedIndex: Int = 0
    private var optionFrames: [CGRect] = []
    private var bubbleLocalRect: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        isHidden = true
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(options: [String], defaultIndex: Int, above keyFrame: CGRect, containerSize: CGSize) {
        self.options = options
        self.selectedIndex = max(0, min(defaultIndex, options.count - 1))

        let cellW: CGFloat = 34
        let cellH: CGFloat = 46
        let hPad: CGFloat = 6
        let vPad: CGFloat = 5
        let bubbleW = CGFloat(options.count) * cellW + hPad * 2
        let bubbleH = cellH + vPad * 2

        let idealX = keyFrame.midX - (CGFloat(selectedIndex) + 0.5) * cellW - hPad
        let margin: CGFloat = 4
        let clampedX = max(margin, min(idealX, max(margin, containerSize.width - margin - bubbleW)))
        let bubbleY = max(2, keyFrame.minY - KeyBalloonGeometry.neck - bubbleH)

        let shadowPad: CGFloat = 10
        self.frame = CGRect(
            x: clampedX - shadowPad,
            y: bubbleY - shadowPad,
            width: bubbleW + shadowPad * 2,
            height: bubbleH + shadowPad * 2
        )
        self.bubbleLocalRect = CGRect(x: shadowPad, y: shadowPad, width: bubbleW, height: bubbleH)

        var rects: [CGRect] = []
        for idx in 0..<options.count {
            rects.append(CGRect(
                x: bubbleLocalRect.minX + hPad + CGFloat(idx) * cellW,
                y: bubbleLocalRect.minY + vPad,
                width: cellW,
                height: cellH
            ))
        }
        self.optionFrames = rects
        self.isHidden = false
        setNeedsDisplay()
    }

    /// Updates selection from a finger point in the container's coordinate space.
    /// Returns `true` if the highlighted option index changed (for haptic feedback).
    @discardableResult
    func track(pointInContainer: CGPoint) -> Bool {
        guard !isHidden, !optionFrames.isEmpty else { return false }
        let localX = pointInContainer.x - frame.minX
        var bestIdx = selectedIndex
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (idx, rect) in optionFrames.enumerated() {
            let d = abs(localX - rect.midX)
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        if bestIdx != selectedIndex {
            selectedIndex = bestIdx
            setNeedsDisplay()
            return true
        }
        return false
    }

    var currentSelection: String? {
        guard !isHidden, options.indices.contains(selectedIndex) else { return nil }
        return options[selectedIndex]
    }

    func dismiss() {
        options = []
        optionFrames = []
        isHidden = true
    }

    override func draw(_ rect: CGRect) {
        guard !options.isEmpty, let ctx = UIGraphicsGetCurrentContext() else { return }
        let pillPath = UIBezierPath(roundedRect: bubbleLocalRect, cornerRadius: 13).cgPath

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 10, color: palette.popupShadow.cgColor)
        ctx.addPath(pillPath)
        ctx.setFillColor(palette.popupBubbleFill.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        if !palette.isDark {
            ctx.saveGState()
            ctx.addPath(pillPath)
            ctx.setStrokeColor(UIColor(white: 0, alpha: 0.08).cgColor)
            ctx.setLineWidth(0.5)
            ctx.strokePath()
            ctx.restoreGState()
        }

        let font = UIFont.systemFont(ofSize: 22, weight: .regular)
        for (idx, opt) in options.enumerated() where idx < optionFrames.count {
            let cell = optionFrames[idx]
            let isSelected = idx == selectedIndex
            if isSelected {
                let highlightRect = cell.insetBy(dx: 1, dy: 2)
                ctx.fillKeycap(highlightRect, fill: palette.accentSelectFill, radius: 9)
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: isSelected ? palette.accentSelectText : palette.keyText,
            ]
            let ns = opt as NSString
            let size = ns.size(withAttributes: attrs)
            ns.draw(
                in: CGRect(
                    x: cell.midX - size.width * 0.5,
                    y: cell.midY - size.height * 0.5,
                    width: size.width,
                    height: size.height
                ),
                withAttributes: attrs
            )
        }
    }
}
