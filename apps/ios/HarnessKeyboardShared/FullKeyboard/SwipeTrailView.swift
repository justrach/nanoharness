// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Smooth tapered glide ribbon drawn above the keys while swiping, fading cleanly on lift.
@MainActor
final class SwipeTrailView: UIView {
    private struct TrailNode {
        let point: CGPoint
        var time: CFTimeInterval
    }

    var palette = FullKeyboardPalette(isDark: false) {
        didSet { if palette != oldValue { setNeedsDisplay() } }
    }

    private var nodes: [TrailNode] = []
    private var displayLink: CADisplayLink?
    private let trailLifetime: CFTimeInterval = 0.24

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

    func begin(at point: CGPoint) {
        nodes = [TrailNode(point: point, time: CACurrentMediaTime())]
        ensureLink()
        setNeedsDisplay()
    }

    func append(_ point: CGPoint) {
        if let last = nodes.last, hypot(point.x - last.point.x, point.y - last.point.y) < 3 {
            return
        }
        nodes.append(TrailNode(point: point, time: CACurrentMediaTime()))
        ensureLink()
        setNeedsDisplay()
    }

    func end() {
        if UIAccessibility.isReduceMotionEnabled {
            clear()
            return
        }
        ensureLink()
    }

    func clear() {
        nodes.removeAll()
        displayLink?.invalidate()
        displayLink = nil
        setNeedsDisplay()
    }

    private func ensureLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func step() {
        let cutoff = CACurrentMediaTime() - trailLifetime
        nodes.removeAll { $0.time < cutoff }
        if nodes.isEmpty {
            displayLink?.invalidate()
            displayLink = nil
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard nodes.count >= 2, let ctx = UIGraphicsGetCurrentContext() else { return }
        let now = CACurrentMediaTime()
        let baseColor = palette.swipeTrailColor

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for idx in 1..<nodes.count {
            let p0 = nodes[idx - 1]
            let p1 = nodes[idx]
            let age = max(0, now - p1.time)
            let progress = max(0, min(1, 1.0 - age / trailLifetime))
            let tailFactor = CGFloat(idx) / CGFloat(nodes.count - 1)
            let alpha = CGFloat(progress) * (0.25 + 0.75 * tailFactor)
            let width = 3.0 + 7.0 * CGFloat(progress) * tailFactor

            ctx.setStrokeColor(baseColor.withAlphaComponent(alpha * 0.85).cgColor)
            ctx.setLineWidth(width)
            ctx.beginPath()
            ctx.move(to: p0.point)
            ctx.addLine(to: p1.point)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    deinit {
        displayLink?.invalidate()
    }
}
