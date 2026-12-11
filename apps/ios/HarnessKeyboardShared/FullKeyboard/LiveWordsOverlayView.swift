import QuartzCore
import UIKit

/// Combined settled + tentative spoken words for the full-keyboard dictation overlay.
nonisolated struct LiveWordsTranscript: Equatable, Sendable {
    var settled: String = ""
    var tentative: String = ""

    init(settled: String = "", tentative: String = "") {
        self.settled = settled
        self.tentative = tentative
    }

    var text: String {
        settled + tentativeJoined
    }

    var tentativeJoined: String {
        guard let last = settled.last, let first = tentative.first,
              !last.isWhitespace, !first.isWhitespace,
              !Self.joinsWithoutSpace(last, first) else {
            return tentative
        }
        return " " + tentative
    }

    var isEmpty: Bool {
        settled.allSatisfy(\.isWhitespace) && tentative.allSatisfy(\.isWhitespace)
    }

    static func joinsWithoutSpace(_ last: Character, _ first: Character) -> Bool {
        if first.isPunctuation { return true }
        guard let a = last.unicodeScalars.first?.value,
              let b = first.unicodeScalars.first?.value else {
            return false
        }
        func isNoSpaceScript(_ v: UInt32) -> Bool {
            (0x3041...0x30FF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0x3000...0x303F).contains(v)
        }
        return isNoSpaceScript(a) || isNoSpaceScript(b)
    }
}

/// Core Animation timing tokens for the live words overlay so updates stay smooth even while
/// audio capture and recognition run concurrently.
nonisolated enum LiveWordsMotion {
    static let change: TimeInterval = 0.30
    static let scroll: TimeInterval = 0.30
    static let reducedChange: TimeInterval = 0.20

    static let keysOut: TimeInterval = 0.20
    static let wordsIn: TimeInterval = 0.30
    static let wordsOut: TimeInterval = 0.15
    static let keysIn: TimeInterval = 0.30
    static let travel: CGFloat = 6.0

    static var curve: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.25, 0.6, 0.3, 1.0)
    }
}

/// Scrolling live transcript view rendered on a TextKit 1 layer only when text changes,
/// fading lines cleanly as they scroll past the top edge band.
@MainActor
final class LiveWordsTextView: UIView {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet {
            if palette != oldValue {
                relayout(animated: false)
            }
        }
    }

    var font = UIFont.systemFont(ofSize: 23, weight: .regular) {
        didSet {
            if font != oldValue {
                relayout(animated: false)
            }
        }
    }

    var placeholder = "Listening…" {
        didSet {
            if placeholder != oldValue {
                relayout(animated: false)
            }
        }
    }

    static let edge: CGFloat = 14

    private let canvas = LiveWordsCanvas()
    private let scroller = UIView()
    private let edgeMask = CAGradientLayer()
    private var text = ""
    private var settled = 0
    private var dropped = 0
    private var scrolled: CGFloat = 0
    private var trimWork: DispatchWorkItem?
    private var generation = 0
    private let reduceMotion = UIAccessibility.isReduceMotionEnabled

    var lineHeight: CGFloat { (font.lineHeight * 1.08).rounded(.up) }
    var scrollOffset: CGFloat { scroller.bounds.origin.y }
    var drawnHeight: CGFloat { canvas.bounds.height }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = true

        scroller.isUserInteractionEnabled = false
        addSubview(scroller)
        scroller.addSubview(canvas)

        edgeMask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
        edgeMask.startPoint = CGPoint(x: 0.5, y: 0)
        edgeMask.endPoint = CGPoint(x: 0.5, y: 1)
        layer.mask = edgeMask
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(text: String, settled: Int) {
        guard text != self.text || settled != self.settled else { return }
        if !text.hasPrefix(String(self.text.prefix(dropped))) || text.count < dropped {
            dropped = 0
        }
        self.text = text
        self.settled = settled
        relayout(animated: window != nil)
        canvas.layer.displayIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMask.frame = bounds
        edgeMask.locations = [0, NSNumber(value: Double(Self.edge / max(1, bounds.height)))]
        scroller.bounds.size = bounds.size
        scroller.center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
        if canvas.bounds.width != bounds.width {
            relayout(animated: false)
        }
    }

    private func relayout(animated: Bool) {
        guard bounds.width > 0 else { return }
        generation += 1
        setBand(clear: false)
        let moves = animated && !reduceMotion
        let attributed = attributedWords()
        let height = canvas.layOut(attributed, width: bounds.width, lineHeight: lineHeight)
        let visible = max(lineHeight, bounds.height - Self.edge)
        let overflow = height - visible
        let target = overflow > 0 ? (overflow / lineHeight).rounded(.up) * lineHeight : 0

        if animated {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = reduceMotion ? LiveWordsMotion.reducedChange : LiveWordsMotion.change
            fade.timingFunction = LiveWordsMotion.curve
            canvas.layer.add(fade, forKey: "words")
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.frame = CGRect(x: 0, y: Self.edge, width: bounds.width, height: max(height, lineHeight))
        CATransaction.commit()
        canvas.setNeedsDisplay()

        if target != scrolled {
            scrolled = target
            let place = { self.scroller.bounds.origin.y = target }
            if moves {
                UIView.animate(
                    springDuration: LiveWordsMotion.scroll,
                    bounce: 0,
                    initialSpringVelocity: 0,
                    delay: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction],
                    animations: place
                )
            } else {
                place()
            }
        }
        scheduleTrim()
    }

    private func attributedWords() -> NSAttributedString {
        let shown = Array(text).dropFirst(dropped)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        let base: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
        guard !shown.isEmpty else {
            return NSAttributedString(
                string: placeholder,
                attributes: base.merging([.foregroundColor: palette.textMuted]) { $1 }
            )
        }
        let inkCount = max(0, min(shown.count, settled - dropped))
        let result = NSMutableAttributedString(
            string: String(shown.prefix(inkCount)),
            attributes: base.merging([.foregroundColor: palette.textBase]) { $1 }
        )
        result.append(NSAttributedString(
            string: String(shown.dropFirst(inkCount)),
            attributes: base.merging([.foregroundColor: palette.textMuted]) { $1 }
        ))
        return result
    }

    private func scheduleTrim() {
        trimWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.trim()
        }
        trimWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + max(LiveWordsMotion.change, LiveWordsMotion.scroll) + 0.05,
            execute: work
        )
    }

    private func trim() {
        let above = Int((scrolled / lineHeight).rounded())
        guard above > 0, canvas.characterStartingLine(above) != nil else { return }
        let started = generation
        CATransaction.begin()
        CATransaction.setAnimationDuration(reduceMotion ? 0 : LiveWordsMotion.reducedChange)
        CATransaction.setAnimationTimingFunction(LiveWordsMotion.curve)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.generation == started else { return }
            self.dropLines(above)
        }
        setBand(clear: true)
        CATransaction.commit()
    }

    private func setBand(clear: Bool) {
        let band = Double(Self.edge / max(1, bounds.height))
        let locations: [NSNumber] = clear
            ? [NSNumber(value: band * 0.99), NSNumber(value: band)]
            : [0, NSNumber(value: band)]
        guard edgeMask.locations != locations else { return }
        if !clear {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }
        edgeMask.locations = locations
        if !clear {
            CATransaction.commit()
        }
    }

    private func dropLines(_ above: Int) {
        guard let start = canvas.characterStartingLine(above) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropped += start
        let shift = CGFloat(above) * lineHeight
        let height = canvas.layOut(attributedWords(), width: bounds.width, lineHeight: lineHeight)
        canvas.frame = CGRect(x: 0, y: Self.edge, width: bounds.width, height: max(height, lineHeight))
        canvas.setNeedsDisplay()
        scrolled -= shift
        scroller.bounds.origin.y = scrolled
        setBand(clear: false)
        CATransaction.commit()
    }
}

@MainActor
private final class LiveWordsCanvas: UIView {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)
    private var lineHeight: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .topLeft
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func layOut(_ text: NSAttributedString, width: CGFloat, lineHeight: CGFloat) -> CGFloat {
        self.lineHeight = lineHeight
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        storage.setAttributedString(text)
        layout.ensureLayout(for: container)
        var lines = 0
        if layout.numberOfGlyphs > 0 {
            layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, _, _ in
                lines += 1
            }
        }
        return CGFloat(lines) * lineHeight
    }

    func characterStartingLine(_ line: Int) -> Int? {
        var index = 0
        var found: Int?
        guard layout.numberOfGlyphs > 0 else { return nil }
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, glyphs, stop in
            if index == line {
                found = self.layout.characterIndexForGlyph(at: glyphs.location)
                stop.pointee = true
            }
            index += 1
        }
        guard let found else { return nil }
        return (storage.string as NSString).substring(to: found).count
    }

    override func draw(_ rect: CGRect) {
        guard layout.numberOfGlyphs > 0 else { return }
        layout.drawGlyphs(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs), at: .zero)
    }
}

/// Full-keyboard dictation takeover overlay replacing the keys with real-time settled and
/// tentative spoken words, while keeping the Globe switcher visible and tapping words to finish.
@MainActor
final class LiveDictationOverlayView: UIView {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet {
            if palette != oldValue {
                render()
            }
        }
    }

    var isCompactHeight: Bool = false {
        didSet {
            if isCompactHeight != oldValue {
                render()
            }
        }
    }

    var textInsets: UIEdgeInsets = UIEdgeInsets(top: 10, left: 16, bottom: 12, right: 16) {
        didSet {
            if textInsets != oldValue {
                setNeedsLayout()
            }
        }
    }

    var globeFrame: CGRect? {
        didSet {
            guard globeFrame != oldValue else { return }
            globeCap.isHidden = globeFrame == nil
            globeCap.frame = globeFrame ?? .zero
            globeCap.setNeedsDisplay()
        }
    }

    var globeRadius: CGFloat = FullKeyboardPalette.cornerRadius {
        didSet {
            globeCap.cornerRadius = globeRadius
        }
    }

    var onFinish: (() -> Void)?
    var shownAt: TimeInterval = ProcessInfo.processInfo.systemUptime
    private(set) var transcript = LiveWordsTranscript()
    let words = LiveWordsTextView()

    private let globeCap = OverlayGlobeKeycapView()
    private var downTouch: (point: CGPoint, time: TimeInterval)?
    private var finished = false

    static let defaultPlaceholder = "Listening…"
    static let settleDelay: TimeInterval = LiveWordsMotion.wordsIn + 0.1
    static let tapSlop: CGFloat = 14
    static let maxTapDuration: TimeInterval = 0.40

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        words.placeholder = Self.defaultPlaceholder
        addSubview(words)

        globeCap.isHidden = true
        globeCap.isUserInteractionEnabled = false
        addSubview(globeCap)

        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Finish dictation") { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.finishOnce() ?? false
                }
            },
        ]
        render()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ next: LiveWordsTranscript, placeholder: String = LiveDictationOverlayView.defaultPlaceholder) {
        if words.placeholder != placeholder {
            words.placeholder = placeholder
        }
        guard next != transcript || words.placeholder != placeholder else { return }
        transcript = next
        accessibilityLabel = next.isEmpty ? placeholder : next.text
        words.show(text: next.text, settled: next.settled.count)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let box = bounds.inset(by: textInsets)
        let w = max(40, box.width)
        let h = max(words.lineHeight, box.height)
        words.frame = CGRect(
            x: box.minX,
            y: box.minY - LiveWordsTextView.edge,
            width: w,
            height: h + LiveWordsTextView.edge
        )
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard bounds.contains(point) else { return false }
        if let globeFrame, globeFrame.contains(point) {
            return false
        }
        return true
    }

    func touchDown(at point: CGPoint, time: TimeInterval) {
        downTouch = (time - shownAt >= Self.settleDelay) ? (point, time) : nil
    }

    func touchMoved(to point: CGPoint) {
        guard let downTouch,
              hypot(point.x - downTouch.point.x, point.y - downTouch.point.y) > Self.tapSlop else {
            return
        }
        self.downTouch = nil
    }

    func touchUp(at point: CGPoint, time: TimeInterval) {
        defer { downTouch = nil }
        guard let downTouch,
              time - downTouch.time < Self.maxTapDuration,
              hypot(point.x - downTouch.point.x, point.y - downTouch.point.y) <= Self.tapSlop else {
            return
        }
        finishOnce()
    }

    @discardableResult
    private func finishOnce() -> Bool {
        guard !finished, let onFinish else { return false }
        finished = true
        onFinish()
        return true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        touchDown(at: touch.location(in: self), time: touch.timestamp)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        touchMoved(to: touch.location(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        touchUp(at: touch.location(in: self), time: touch.timestamp)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        downTouch = nil
    }

    override func accessibilityActivate() -> Bool {
        finishOnce()
    }

    private func render() {
        globeCap.palette = palette
        globeCap.isCompact = isCompactHeight
        words.palette = palette
        words.font = UIFont.systemFont(ofSize: isCompactHeight ? 19 : 23, weight: .regular)
        accessibilityLabel = transcript.isEmpty ? words.placeholder : transcript.text
    }
}

@MainActor
private final class OverlayGlobeKeycapView: UIView {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet {
            if palette != oldValue { setNeedsDisplay() }
        }
    }

    var isCompact = false {
        didSet {
            if isCompact != oldValue { setNeedsDisplay() }
        }
    }

    var cornerRadius = FullKeyboardPalette.cornerRadius {
        didSet {
            if cornerRadius != oldValue { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.fillKeycap(bounds, fill: palette.functionFill, shadow: palette.keyShadow, radius: cornerRadius)
        let config = UIImage.SymbolConfiguration(pointSize: isCompact ? 15.5 : 17.5, weight: .medium)
        guard let img = UIImage(systemName: "globe", withConfiguration: config)?
            .withTintColor(palette.keyText, renderingMode: .alwaysOriginal) else {
            return
        }
        img.draw(at: CGPoint(x: bounds.midX - img.size.width * 0.5, y: bounds.midY - img.size.height * 0.5))
    }
}
