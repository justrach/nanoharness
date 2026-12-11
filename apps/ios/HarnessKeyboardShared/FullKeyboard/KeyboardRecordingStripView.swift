// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Active dictation strip showing DotMeter, live streaming words, Cancel (`✕`), and Done (`✓`),
/// using a calm spinner inside Done's spot while capture is starting or audio is processing.
@MainActor
final class KeyboardRecordingStripView: UIView {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet { if palette != oldValue { applyPalette() } }
    }

    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?

    private let dotMeter = DotMeterView()
    private let previewLabel = UILabel()
    private let cancelButton = UIButton(type: .system)
    private let doneButton = UIButton(type: .system)
    private let doneSpinner = UIActivityIndicatorView(style: .medium)
    private var showsSpinner = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        setupViews()
        applyPalette()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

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

        // Calm starting state: spinner sits in Done's spot until audio arrives, and again while transcribing.
        let needSpinner = isStarting || isProcessing
        setSpinnerShown(needSpinner)
    }

    private func setSpinnerShown(_ show: Bool) {
        guard show != showsSpinner else { return }
        showsSpinner = show
        doneButton.isEnabled = !show
        let checkConfig = UIImage.SymbolConfiguration(pointSize: 13.5, weight: .bold)
        if show {
            doneButton.setImage(nil, for: .normal)
            doneSpinner.startAnimating()
        } else {
            doneSpinner.stopAnimating()
            doneButton.setImage(UIImage(systemName: "checkmark", withConfiguration: checkConfig), for: .normal)
        }
    }

    private func setupViews() {
        addSubview(dotMeter)

        previewLabel.numberOfLines = 1
        previewLabel.lineBreakMode = .byTruncatingHead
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

        let meterW: CGFloat = 68
        let meterH: CGFloat = 22
        dotMeter.frame = CGRect(x: sidePad, y: (h - meterH) * 0.5, width: meterW, height: meterH)

        let labelX = dotMeter.frame.maxX + 10
        let labelMaxX = cancelFrame.minX - 8
        previewLabel.frame = CGRect(x: labelX, y: 4, width: max(20, labelMaxX - labelX), height: h - 8)
    }

    private func applyPalette() {
        dotMeter.palette = palette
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
