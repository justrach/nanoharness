// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import CoreGraphics
import UIKit

/// Calibrated light/dark color system matching iOS 26/27 Liquid Glass keyboards.
struct FullKeyboardPalette: Equatable, Sendable {
    let isDark: Bool

    static func isDark(traits: UITraitCollection) -> Bool {
        traits.userInterfaceStyle == .dark
    }

    private static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    var textBase: UIColor { isDark ? .white : .black }
    var textMuted: UIColor { isDark ? UIColor(white: 1, alpha: 0.56) : Self.rgb(0x525763) }

    var keyText: UIColor { isDark ? .white : .black }
    var keyTextMuted: UIColor { textMuted }

    var keyFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.16) : .white }
    var keyHeldFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.32) : Self.rgb(0xDEDEDE) }
    var functionFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.09) : UIColor(white: 0, alpha: 0.065) }
    var functionHeldFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.44) : Self.rgb(0xC5C5C9) }
    var spaceHeldFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.10) : Self.rgb(0xF2F2F7) }

    var popupBubbleFill: UIColor { isDark ? Self.rgb(0x3F3F41) : .white }
    var popupShadow: UIColor { UIColor(white: 0, alpha: isDark ? 0.42 : 0.18) }

    var stripText: UIColor { isDark ? UIColor(white: 1, alpha: 0.72) : UIColor(white: 0, alpha: 0.74) }
    var stripMutedText: UIColor { isDark ? UIColor(white: 1, alpha: 0.44) : UIColor(white: 0, alpha: 0.48) }
    var stripDivider: UIColor { isDark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.07) }
    var stripPillFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.18) : UIColor(white: 1, alpha: 0.65) }
    var stripPillText: UIColor { isDark ? .white : UIColor(white: 0, alpha: 0.85) }
    var stripButtonPressedFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.24) : UIColor(white: 0, alpha: 0.13) }

    var chipFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.065) }

    var actionFill: UIColor { Self.rgb(0x007AFF) }
    var actionPressedFill: UIColor { Self.rgb(0x0062CC) }
    var actionDisabledFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.39) : Self.rgb(0xBFC0C5) }
    var returnDisabledInk: UIColor { keyText.withAlphaComponent(0.20) }

    var warmCore: UIColor { Self.rgb(0xFF9500) }
    var recordingRed: UIColor { Self.rgb(0xFF3B30) }
    var swipeTrailColor: UIColor { isDark ? Self.rgb(0x5AC8FA, alpha: 0.82) : Self.rgb(0x007AFF, alpha: 0.72) }

    static let cornerRadius: CGFloat = 8.5
}

extension CGContext {
    func fillKeycap(
        _ rect: CGRect,
        fill: UIColor,
        shadow: UIColor = .clear,
        radius: CGFloat = FullKeyboardPalette.cornerRadius
    ) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath
        saveGState()
        if shadow != .clear {
            setShadow(offset: CGSize(width: 0, height: 1), blur: 0.5, color: shadow.cgColor)
        }
        addPath(path)
        setFillColor(fill.cgColor)
        fillPath()
        restoreGState()
    }
}
