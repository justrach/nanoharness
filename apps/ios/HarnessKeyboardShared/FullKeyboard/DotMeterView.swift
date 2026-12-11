// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Reactive dot-matrix audio scope for the recording strip, rendered smoothly at 60-120 fps in
/// CoreGraphics with zero GPU texture allocation inside the 60 MB keyboard extension.
@MainActor
final class DotMeterView: UIView {
    enum Mode: Equatable {
        case idle
        case recording
        case processing
    }

    var palette = FullKeyboardPalette(isDark: false) {
        didSet { if palette != oldValue { setNeedsDisplay() } }
    }

    var mode: Mode = .idle {
        didSet {
            if mode != oldValue {
                updateLink()
                setNeedsDisplay()
            }
        }
    }

    /// Raw instantaneous loudness level in `[0, 1]`.
    var level: Double = 0 {
        didSet {
            targetLevel = Float(max(0, min(1, level)))
        }
    }

    private var columns = 20
    private let rows = 5
    private var history: [Float] = Array(repeating: 0.08, count: 20)
    private var smoothedLevel: Float = 0.08
    private var targetLevel: Float = 0.08
    private var phase: Float = 0
    private var displayLink: CADisplayLink?
    private var lastTickTime: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLink()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncColumnsForWidth()
    }

    private func syncColumnsForWidth() {
        guard bounds.width > 8 else { return }
        let desired = max(16, min(48, Int((bounds.width / 5.6).rounded())))
        guard desired != columns else { return }
        if history.isEmpty {
            history = Array(repeating: 0.08, count: desired)
        } else if desired > history.count {
            let pad = Array(repeating: history.first ?? 0.08, count: desired - history.count)
            history = pad + history
        } else {
            history = Array(history.suffix(desired))
        }
        columns = desired
        setNeedsDisplay()
    }

    private func updateLink() {
        let shouldAnimate = window != nil && (mode == .recording || mode == .processing)
        if shouldAnimate {
            guard displayLink == nil else { return }
            lastTickTime = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        let dt = Float(max(0.004, min(0.05, now - lastTickTime)))
        lastTickTime = now
        phase += dt * (mode == .processing ? 4.8 : 6.4)

        let alpha = 1.0 - exp(-dt * 14.0)
        smoothedLevel += (targetLevel - smoothedLevel) * alpha

        if UIAccessibility.isReduceMotionEnabled {
            setNeedsDisplay()
            return
        }

        // Scroll dot history subtly every tick while synthesizing smooth bell-curved waves.
        for i in 0..<(columns - 1) {
            history[i] = history[i] * 0.68 + history[i + 1] * 0.32
        }
        let ripple = 0.5 + 0.5 * sin(phase)
        let latest = mode == .processing
            ? (0.28 + 0.32 * ripple)
            : max(0.10, min(1.0, smoothedLevel * (0.72 + 0.28 * ripple)))
        history[columns - 1] = latest
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        syncColumnsForWidth()
        guard let ctx = UIGraphicsGetCurrentContext(), bounds.width > 4, bounds.height > 4 else { return }

        let dotDiameter: CGFloat = 2.6
        let spacingX = (bounds.width - dotDiameter) / CGFloat(max(1, columns - 1))
        let spacingY = min(4.2, (bounds.height - dotDiameter) / CGFloat(max(1, rows - 1)))
        let totalH = CGFloat(rows - 1) * spacingY + dotDiameter
        let startY = bounds.midY - totalH * 0.5 + dotDiameter * 0.5
        let midRow = CGFloat(rows - 1) * 0.5

        let activeColor: UIColor = switch mode {
        case .idle: palette.textMuted
        case .recording: palette.warmCore
        case .processing: palette.actionFill
        }

        for col in 0..<columns {
            let amp = max(0.08, min(1.0, CGFloat(history[col])))
            let colCenterNorm = abs(CGFloat(col) - CGFloat(columns - 1) * 0.5) / CGFloat(max(1, columns / 2))
            let envelope = 1.0 - 0.35 * colCenterNorm * colCenterNorm
            let heightReach = amp * envelope * midRow

            let x = bounds.minX + dotDiameter * 0.5 + CGFloat(col) * spacingX
            for row in 0..<rows {
                let distFromCenter = abs(CGFloat(row) - midRow)
                let isLit = distFromCenter <= heightReach + 0.35
                let dotAlpha: CGFloat
                let radiusScale: CGFloat
                if isLit {
                    let proximity = max(0, 1.0 - distFromCenter / max(0.5, heightReach + 0.5))
                    dotAlpha = mode == .processing ? (0.45 + 0.5 * proximity) : (0.65 + 0.35 * proximity)
                    radiusScale = 0.85 + 0.25 * proximity
                } else {
                    dotAlpha = palette.isDark ? 0.14 : 0.12
                    radiusScale = 0.72
                }
                let r = (dotDiameter * 0.5) * radiusScale
                let y = startY + CGFloat(row) * spacingY
                ctx.setFillColor(activeColor.withAlphaComponent(dotAlpha).cgColor)
                ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
        }
    }

    deinit {
        displayLink?.invalidate()
    }
}
