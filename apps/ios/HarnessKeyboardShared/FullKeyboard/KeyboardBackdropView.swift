// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

/// Soft frosted glass platter behind the keys with 26 pt top-corner circular rounding.
@MainActor
final class KeyboardBackdropView: UIView {
    static let panelCornerRadius: CGFloat = 26
    static let rimInset: CGFloat = 1

    private let material = UIVisualEffectView(effect: nil)
    private let shade = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear

        material.isUserInteractionEnabled = false
        material.clipsToBounds = true
        material.layer.cornerCurve = .circular
        material.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        addSubview(material)

        shade.isUserInteractionEnabled = false
        shade.backgroundColor = .black
        material.contentView.addSubview(shade)

        applyAppearance()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: KeyboardBackdropView, _) in
            view.applyAppearance()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let dx = min(Self.rimInset, bounds.width / 2)
        let dy = min(Self.rimInset, bounds.height)
        let rect = CGRect(x: bounds.minX + dx, y: bounds.minY + dy, width: bounds.width - 2 * dx, height: bounds.height - dy)
        material.frame = rect
        material.layer.cornerRadius = max(0, min(Self.panelCornerRadius - Self.rimInset, rect.width / 2, rect.height))
        shade.frame = material.bounds
    }

    private func applyAppearance() {
        let isDark = FullKeyboardPalette.isDark(traits: traitCollection)
        material.effect = UIBlurEffect(style: isDark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
        shade.alpha = isDark ? 0.22 : 0.0
    }
}
