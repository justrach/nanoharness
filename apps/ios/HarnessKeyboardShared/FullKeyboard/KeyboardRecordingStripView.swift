// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import QuartzCore
import UIKit

/// Animation timings for the recording bar transition across the top strip.
nonisolated enum StripMotion {
    static let settle: TimeInterval = 0.30
    static let settleExit: TimeInterval = 0.24
    static let grow: TimeInterval = 0.40
    static let shrink: TimeInterval = 0.32
    static let markExit: TimeInterval = 0.15
    static let reducedFade: TimeInterval = 0.18
    static let controlScale: CGFloat = 0.86
}

/// Travelling soft alpha mask separating suggestions from the recording bar during reveal/dismiss.
/// Uses `UIView` subviews so Core Animation springs animate frames smoothly at 120 Hz.
@MainActor
final class StripRevealMask: UIView {
    static let feather: CGFloat = 22
    private static let span: CGFloat = 1200

    let opaqueAfter: Bool
    private let solidPart = UIView()
    private let featherView = UIImageView()

    init(opaqueAfter: Bool) {
        self.opaqueAfter = opaqueAfter
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        solidPart.backgroundColor = .black
        featherView.image = Self.makeGradientImage(opaqueAfter: opaqueAfter)
        featherView.contentMode = .scaleToFill
        addSubview(solidPart)
        addSubview(featherView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func place(bandStart: CGFloat) {
        let h = max(120, bounds.height)
        featherView.frame = CGRect(x: bandStart, y: 0, width: Self.feather, height: h)
        if opaqueAfter {
            solidPart.frame = CGRect(x: bandStart + Self.feather, y: 0, width: Self.span, height: h)
        } else {
            solidPart.frame = CGRect(x: bandStart - Self.span, y: 0, width: Self.span, height: h)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = max(120, bounds.height)
        if featherView.frame.height != h {
            featherView.frame.size.height = h
            solidPart.frame.size.height = h
        }
    }

    private static func makeGradientImage(opaqueAfter: Bool) -> UIImage {
        let size = CGSize(width: feather, height: 4)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let colors = opaqueAfter
                ? [UIColor.clear.cgColor, UIColor.black.cgColor]
                : [UIColor.black.cgColor, UIColor.clear.cgColor]
            let space = CGColorSpaceCreateDeviceRGB()
            guard let grad = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]) else {
                return
            }
            ctx.cgContext.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: size.width, y: 0),
                options: []
            )
        }
    }
}

/// Active dictation strip showing a wide reactive DotMeter, optional inline preview when full-keyboard
/// overlay is off, Cancel (`✕`), and Done (`✓` / calm spinner while starting or transcribing).
@MainActor
final class KeyboardRecordingStripView: UIView {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet { if palette != oldValue { applyPalette() } }
    }

    var showsInlinePreview: Bool = false {
        didSet {
            if showsInlinePreview != oldValue {
                previewLabel.isHidden = !showsInlinePreview
                setNeedsLayout()
            }
        }
    }

    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?

    private let wellView = UIView()
    private let dotMeter = DotMeterView()
    private let previewLabel = UILabel()
    private let cancelButton = UIButton(type: .system)
    private let doneButton = UIButton(type: .system)
    private let doneSpinner = UIActivityIndicatorView(style: .medium)
    private var showsSpinner = false
    private var hasUpdatedPhase = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        setupViews()
        applyPalette()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var wellFrame: CGRect { wellView.frame }

    var dotsMask: StripRevealMask? {
        get { wellView.mask as? StripRevealMask }
        set { wellView.mask = newValue }
    }

    func update(
        statusText: String,
        settledLiveText: String,
        volatileLiveText: String,
        level: Double,
        isStarting: Bool,
        isProcessing: Bool,
        isRecording: Bool
    ) {
        dotMeter.mode = isProcessing ? .processing : (isRecording ? .recording : .idle)
        dotMeter.level = level

        let combinedSettled = settledLiveText.trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedVolatile = volatileLiveText.trimmingCharacters(in: .whitespacesAndNewlines)

        if !combinedSettled.isEmpty || !combinedVolatile.isEmpty {
            let attributed = NSMutableAttributedString()
            if !combinedSettled.isEmpty {
                attributed.append(NSAttributedString(
                    string: combinedSettled,
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 13.5, weight: .medium),
                        .foregroundColor: palette.textBase,
                    ]
                ))
            }
            if !combinedVolatile.isEmpty {
                if !combinedSettled.isEmpty {
                    attributed.append(NSAttributedString(string: " "))
                }
                attributed.append(NSAttributedString(
                    string: combinedVolatile,
                    attributes: [
                        .font: UIFont.systemFont(ofSize: 13.5, weight: .regular),
                        .foregroundColor: palette.textMuted,
                    ]
                ))
            }
            previewLabel.lineBreakMode = .byTruncatingHead
            previewLabel.attributedText = attributed
        } else {
            previewLabel.lineBreakMode = .byTruncatingTail
            previewLabel.attributedText = NSAttributedString(
                string: statusText,
                attributes: [
                    .font: UIFont.systemFont(ofSize: 13.5, weight: .medium),
                    .foregroundColor: palette.stripText,
                ]
            )
        }

        let needSpinner = isStarting || isProcessing
        setSpinnerShown(needSpinner, animated: hasUpdatedPhase && window != nil)
        hasUpdatedPhase = true
    }

    func setControls(shown: Bool) {
        let moves = !UIAccessibility.isReduceMotionEnabled
        let s = StripMotion.controlScale
        let small = CGAffineTransform(scaleX: s, y: s)
        doneButton.alpha = shown ? 1 : 0
        cancelButton.alpha = shown ? 1 : 0
        doneButton.transform = (shown || !moves) ? .identity : small
        let tuck = doneButton.center.x - cancelButton.center.x
        cancelButton.transform = (shown || !moves)
            ? .identity
            : CGAffineTransform(translationX: tuck, y: 0).scaledBy(x: s, y: s)
        doneSpinner.alpha = (shown && showsSpinner) ? 1 : 0
        doneSpinner.transform = (shown || !moves) ? .identity : small
    }

    private func setSpinnerShown(_ show: Bool, animated: Bool) {
        guard show != showsSpinner || !hasUpdatedPhase else { return }
        showsSpinner = show
        doneButton.isEnabled = !show
        let checkConfig = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .bold)
        if !animated {
            if show {
                doneButton.setImage(nil, for: .normal)
                doneSpinner.alpha = 1
                doneSpinner.transform = .identity
                doneSpinner.startAnimating()
            } else {
                doneSpinner.alpha = 0
                doneSpinner.stopAnimating()
                doneButton.setImage(UIImage(systemName: "checkmark", withConfiguration: checkConfig), for: .normal)
            }
            return
        }

        let moves = !UIAccessibility.isReduceMotionEnabled
        let small = CGAffineTransform(scaleX: 0.6, y: 0.6)
        if show {
            doneButton.setImage(nil, for: .normal)
            doneSpinner.alpha = 0
            doneSpinner.transform = moves ? small : .identity
            doneSpinner.startAnimating()
            UIView.animate(
                springDuration: StripMotion.settle,
                bounce: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.doneSpinner.alpha = 1
                self.doneSpinner.transform = .identity
            }
        } else {
            doneButton.setImage(UIImage(systemName: "checkmark", withConfiguration: checkConfig), for: .normal)
            UIView.animate(
                springDuration: StripMotion.markExit,
                bounce: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.doneSpinner.alpha = 0
                if moves { self.doneSpinner.transform = small }
            } completion: { _ in
                if !self.showsSpinner {
                    self.doneSpinner.stopAnimating()
                }
            }
        }
    }

    private func setupViews() {
        wellView.layer.cornerRadius = 15
        wellView.layer.cornerCurve = .continuous
        wellView.clipsToBounds = true
        addSubview(wellView)
        wellView.addSubview(dotMeter)

        previewLabel.numberOfLines = 1
        previewLabel.lineBreakMode = .byTruncatingHead
        previewLabel.isHidden = !showsInlinePreview
        addSubview(previewLabel)

        let xConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        cancelButton.setImage(UIImage(systemName: "xmark", withConfiguration: xConfig), for: .normal)
        cancelButton.layer.cornerRadius = 15
        cancelButton.layer.cornerCurve = .continuous
        cancelButton.accessibilityLabel = "Cancel dictation"
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        addSubview(cancelButton)

        let checkConfig = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .bold)
        doneButton.setImage(UIImage(systemName: "checkmark", withConfiguration: checkConfig), for: .normal)
        doneButton.layer.cornerRadius = 15
        doneButton.layer.cornerCurve = .continuous
        doneButton.accessibilityLabel = "Finish dictation"
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        addSubview(doneButton)

        doneSpinner.hidesWhenStopped = true
        doneSpinner.isUserInteractionEnabled = false
        addSubview(doneSpinner)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let sidePad: CGFloat = 10
        let btnSize: CGFloat = 30
        let btnGap: CGFloat = 8

        let doneFrame = CGRect(x: bounds.width - sidePad - btnSize, y: (h - btnSize) * 0.5, width: btnSize, height: btnSize)
        let cancelFrame = CGRect(x: doneFrame.minX - btnGap - btnSize, y: (h - btnSize) * 0.5, width: btnSize, height: btnSize)
        doneButton.frame = doneFrame
        cancelButton.frame = cancelFrame
        doneSpinner.center = CGPoint(x: doneFrame.midX, y: doneFrame.midY)

        let wellH: CGFloat = 30
        let wellMaxX = cancelFrame.minX - 10
        if showsInlinePreview {
            let wellW: CGFloat = 76
            wellView.frame = CGRect(x: sidePad, y: (h - wellH) * 0.5, width: wellW, height: wellH)
            dotMeter.frame = wellView.bounds.insetBy(dx: 4, dy: 4)
            let labelX = wellView.frame.maxX + 10
            previewLabel.frame = CGRect(x: labelX, y: 4, width: max(20, wellMaxX - labelX), height: h - 8)
        } else {
            let wellW = max(76, wellMaxX - sidePad)
            wellView.frame = CGRect(x: sidePad, y: (h - wellH) * 0.5, width: wellW, height: wellH)
            dotMeter.frame = wellView.bounds.insetBy(dx: 8, dy: 4)
            previewLabel.frame = .zero
        }
    }

    private func applyPalette() {
        dotMeter.palette = palette
        wellView.backgroundColor = palette.chipFill
        cancelButton.backgroundColor = palette.functionFill
        cancelButton.tintColor = palette.textBase
        doneButton.backgroundColor = palette.actionFill
        doneButton.tintColor = .white
        doneSpinner.color = .white
    }

    @objc private func cancelTapped() {
        onCancel?()
    }

    @objc private func doneTapped() {
        onDone?()
    }
}
