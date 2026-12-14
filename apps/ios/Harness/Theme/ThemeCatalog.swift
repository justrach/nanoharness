// The desktop's built-in theme registry, read from `themes.json`.
//
// `themes.json` is a hand-kept copy of the desktop's catalog
// (`apps/nano/themes.json`); nothing generates it. The Codegraff variants are
// checked against `protocol/desktop/theme.json` and the desktop catalog by
// ParityTests (`testHostOutcomesCodegraff…`), so a drift there fails CI. The
// other families are not checked, and the phone lacks the desktop's Harp
// variants. Only the roles the phone paints are decoded; the rest of each
// variant is ignored.

import SwiftUI

struct ThemeCatalog: Decodable {
    let families: [ThemeFamily]

    static let builtin: ThemeCatalog = {
        guard let url = Bundle.main.url(forResource: "themes", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(ThemeCatalog.self, from: data)
        else { preconditionFailure("themes.json is missing or malformed") }
        return catalog
    }()

    var variants: [ThemeVariant] { families.flatMap(\.variants) }

    func variant(_ id: String) -> ThemeVariant? {
        variants.first { $0.id == id }
    }

    /// Families with at least one variant of `appearance`, in registry order.
    func families(for appearance: ThemeAppearance) -> [ThemeFamily] {
        families.filter { $0.variants.contains { $0.appearance == appearance } }
    }
}

struct ThemeFamily: Decodable, Identifiable {
    let id: String
    let name: String
    let variants: [ThemeVariant]
}

enum ThemeAppearance: String, Decodable {
    case light, dark

    var colorScheme: ColorScheme { self == .dark ? .dark : .light }
}

struct ThemeVariant: Decodable, Identifiable, Equatable {
    let id: String
    let familyId: String
    let name: String
    let appearance: ThemeAppearance
    let colors: Colors
    let accent: Accent
    let syntax: [String: HexColor]
    let terminal: Terminal

    struct Terminal: Decodable, Equatable {
        let ansi: [HexColor]
    }

    struct Colors: Decodable, Equatable {
        let background, shell, raised, card, dialog, hover, active: HexColor
        let border, borderStrong, text, textMuted, textFaint: HexColor
        let danger, dangerMuted, warning, success, input: HexColor
    }

    struct Accent: Decodable, Equatable {
        let primary, strong, wash, on, selection, caret, activity: HexColor
        /// Lighter chip text in the accent family. Present on Codegraff Dark
        /// so inline code can stay 7:1 on a tinted wash.
        let chip: HexColor?
        /// The accent family's light, mid and deep tones (the desktop's `GlyphPalette`), top row first.
        let glyph: [HexColor]?
    }
}

/// A CSS hex color (`#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`) — the encoding
/// the Rust `Color` serializes to.
struct HexColor: Decodable, Equatable {
    let red, green, blue, alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha)
    }

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let parsed = HexColor(raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "expected a CSS hex color, got \(raw)"))
        }
        self = parsed
    }

    init?(_ css: String) {
        guard css.hasPrefix("#") else { return nil }
        var digits = Array(css.dropFirst())
        if digits.count == 3 || digits.count == 4 {
            digits = digits.flatMap { [$0, $0] }
        }
        guard digits.count == 6 || digits.count == 8,
              let value = UInt64(String(digits), radix: 16)
        else { return nil }
        let bytes = digits.count == 8 ? value : value << 8 | 0xff
        red = Double(bytes >> 24 & 0xff) / 255
        green = Double(bytes >> 16 & 0xff) / 255
        blue = Double(bytes >> 8 & 0xff) / 255
        alpha = Double(bytes & 0xff) / 255
    }

    func withAlpha(_ a: Double) -> HexColor {
        HexColor(red: red, green: green, blue: blue, alpha: a)
    }

    /// GPU-style 8-bit over, matching `themes.over` on desktop.
    func overlaid(with top: HexColor) -> HexColor {
        let a = (top.alpha * 255).rounded() / 255
        func ch(_ b: Double, _ t: Double) -> Double {
            ((b + (t - b) * a) * 255).rounded() / 255
        }
        return HexColor(red: ch(red, top.red), green: ch(green, top.green), blue: ch(blue, top.blue), alpha: 1)
    }
}
