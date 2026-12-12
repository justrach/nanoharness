// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import CoreGraphics
import UIKit

/// Selectable colorways styling the keyboard keycaps, pop-ups, and return key while
/// preserving system light/dark glass behind the keys and suggestion strip.
nonisolated enum KeyboardColorTheme: String, Codable, CaseIterable, Equatable, Sendable {
    case automatic
    case black
    case white
    case navy
    case forest
    case ember
    case burgundy

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .black: "Black"
        case .white: "White"
        case .navy: "Navy"
        case .forest: "Forest"
        case .ember: "Ember"
        case .burgundy: "Burgundy"
        }
    }

    var colors: KeyboardThemeColors? {
        switch self {
        case .automatic: nil
        case .black: .black
        case .white: .white
        case .navy: .navy
        case .forest: .forest
        case .ember: .ember
        case .burgundy: .burgundy
        }
    }

    var swatchColor: UIColor {
        colors?.keyFill ?? .systemGray2
    }
}

nonisolated struct KeyboardThemeColors: Equatable, Sendable {
    let hasDarkLabels: Bool

    private let keyFillRGB: UInt32
    private let keyHeldFillRGB: UInt32
    private let functionHeldFillRGB: UInt32
    private let spaceHeldFillRGB: UInt32
    private let bubbleFillRGB: UInt32
    private let accentSelectFillRGB: UInt32
    private let actionFillRGB: UInt32
    private let actionPressedFillRGB: UInt32

    init(
        hasDarkLabels: Bool = false,
        keyFill: UInt32,
        keyHeldFill: UInt32,
        functionHeldFill: UInt32,
        spaceHeldFill: UInt32,
        bubbleFill: UInt32,
        accentSelectFill: UInt32,
        actionFill: UInt32,
        actionPressedFill: UInt32
    ) {
        self.hasDarkLabels = hasDarkLabels
        self.keyFillRGB = keyFill
        self.keyHeldFillRGB = keyHeldFill
        self.functionHeldFillRGB = functionHeldFill
        self.spaceHeldFillRGB = spaceHeldFill
        self.bubbleFillRGB = bubbleFill
        self.accentSelectFillRGB = accentSelectFill
        self.actionFillRGB = actionFill
        self.actionPressedFillRGB = actionPressedFill
    }

    private static func color(_ value: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    var keyFill: UIColor { Self.color(keyFillRGB) }
    var keyHeldFill: UIColor { Self.color(keyHeldFillRGB) }
    var functionHeldFill: UIColor { Self.color(functionHeldFillRGB) }
    var spaceHeldFill: UIColor { Self.color(spaceHeldFillRGB) }
    var bubbleFill: UIColor { Self.color(bubbleFillRGB) }
    var accentSelectFill: UIColor { Self.color(accentSelectFillRGB) }
    var actionFill: UIColor { Self.color(actionFillRGB) }
    var actionPressedFill: UIColor { Self.color(actionPressedFillRGB) }

    static let black = KeyboardThemeColors(
        keyFill: 0x000000,
        keyHeldFill: 0x3A3A3C,
        functionHeldFill: 0x48484A,
        spaceHeldFill: 0x1C1C1E,
        bubbleFill: 0x1C1C1E,
        accentSelectFill: 0x3A3A3C,
        actionFill: 0x007AFF,
        actionPressedFill: 0x0062CC
    )

    static let white = KeyboardThemeColors(
        hasDarkLabels: true,
        keyFill: 0xFFFFFF,
        keyHeldFill: 0xDEDEDE,
        functionHeldFill: 0xC5C5C9,
        spaceHeldFill: 0xF2F2F7,
        bubbleFill: 0xFFFFFF,
        accentSelectFill: 0xE3E3E6,
        actionFill: 0x007AFF,
        actionPressedFill: 0x0062CC
    )

    static let navy = KeyboardThemeColors(
        keyFill: 0x294875,
        keyHeldFill: 0x476796,
        functionHeldFill: 0x4F70A0,
        spaceHeldFill: 0x355482,
        bubbleFill: 0x345381,
        accentSelectFill: 0x4F70A0,
        actionFill: 0x2563EB,
        actionPressedFill: 0x1D4ED8
    )

    static let forest = KeyboardThemeColors(
        keyFill: 0x215339,
        keyHeldFill: 0x417257,
        functionHeldFill: 0x4A7B5F,
        spaceHeldFill: 0x2E6045,
        bubbleFill: 0x2D5E44,
        accentSelectFill: 0x4A7B5F,
        actionFill: 0x1F7A4C,
        actionPressedFill: 0x186B41
    )

    static let ember = KeyboardThemeColors(
        keyFill: 0x6E3524,
        keyHeldFill: 0x905441,
        functionHeldFill: 0x995D4A,
        spaceHeldFill: 0x7B4230,
        bubbleFill: 0x7A402E,
        accentSelectFill: 0x995D4A,
        actionFill: 0xC2410C,
        actionPressedFill: 0x9A3412
    )

    static let burgundy = KeyboardThemeColors(
        keyFill: 0x6F303C,
        keyHeldFill: 0x924F5A,
        functionHeldFill: 0x9B5763,
        spaceHeldFill: 0x7D3D48,
        bubbleFill: 0x7C3B47,
        accentSelectFill: 0x9B5763,
        actionFill: 0xBC4059,
        actionPressedFill: 0x9E354A
    )
}

/// Calibrated light/dark color system matching iOS 26/27 Liquid Glass keyboards.
struct FullKeyboardPalette: Equatable, Sendable {
    let isDark: Bool
    let theme: KeyboardColorTheme

    init(isDark: Bool, theme: KeyboardColorTheme = .automatic) {
        self.isDark = isDark
        self.theme = theme
    }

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

    private var customColors: KeyboardThemeColors? { theme.colors }

    var textBase: UIColor { isDark ? .white : .black }
    var textMuted: UIColor { isDark ? UIColor(white: 1, alpha: 0.56) : Self.rgb(0x525763) }

    var keyText: UIColor {
        if let c = customColors {
            return c.hasDarkLabels ? .black : .white
        }
        return isDark ? .white : .black
    }

    var keyTextMuted: UIColor {
        if let c = customColors {
            return c.hasDarkLabels ? UIColor(white: 0, alpha: 0.56) : UIColor(white: 1, alpha: 0.68)
        }
        return textMuted
    }

    var keyFill: UIColor {
        customColors?.keyFill ?? (isDark ? UIColor(white: 1, alpha: 0.16) : .white)
    }

    var keyHeldFill: UIColor {
        customColors?.keyHeldFill ?? (isDark ? UIColor(white: 1, alpha: 0.32) : Self.rgb(0xDEDEDE))
    }

    var functionFill: UIColor {
        customColors?.keyFill ?? (isDark ? UIColor(white: 1, alpha: 0.09) : UIColor(white: 0, alpha: 0.065))
    }

    var functionHeldFill: UIColor {
        customColors?.functionHeldFill ?? (isDark ? UIColor(white: 1, alpha: 0.44) : Self.rgb(0xC5C5C9))
    }

    var spaceHeldFill: UIColor {
        customColors?.spaceHeldFill ?? (isDark ? UIColor(white: 1, alpha: 0.10) : Self.rgb(0xF2F2F7))
    }

    var popupBubbleFill: UIColor {
        customColors?.bubbleFill ?? (isDark ? Self.rgb(0x3F3F41) : .white)
    }

    var accentSelectFill: UIColor {
        customColors?.accentSelectFill ?? actionFill
    }

    var accentSelectText: UIColor {
        if let c = customColors {
            return c.hasDarkLabels ? .black : .white
        }
        return .white
    }

    var popupShadow: UIColor { UIColor(white: 0, alpha: isDark ? 0.42 : 0.18) }
    var keyShadow: UIColor { UIColor(white: 0, alpha: isDark ? 0.34 : 0.22) }

    var shiftActiveFill: UIColor {
        if let c = customColors {
            return c.hasDarkLabels ? actionFill : .white
        }
        return isDark ? keyHeldFill : .white
    }

    var shiftActiveText: UIColor {
        if let c = customColors {
            return c.hasDarkLabels ? .white : .black
        }
        return isDark ? .white : .black
    }

    var stripText: UIColor { isDark ? UIColor(white: 1, alpha: 0.72) : UIColor(white: 0, alpha: 0.74) }
    var stripMutedText: UIColor { isDark ? UIColor(white: 1, alpha: 0.44) : UIColor(white: 0, alpha: 0.48) }
    var stripDivider: UIColor { isDark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.07) }
    var stripPillFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.18) : UIColor(white: 1, alpha: 0.65) }
    var stripPillText: UIColor { isDark ? .white : UIColor(white: 0, alpha: 0.85) }
    var stripButtonPressedFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.24) : UIColor(white: 0, alpha: 0.13) }

    var chipFill: UIColor { isDark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.065) }

    var actionFill: UIColor { customColors?.actionFill ?? Self.rgb(0x007AFF) }
    var actionPressedFill: UIColor { customColors?.actionPressedFill ?? Self.rgb(0x0062CC) }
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
