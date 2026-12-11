// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import Foundation

/// Long-press diacritic and symbol alternatives following iOS English/multilingual conventions.
nonisolated enum AccentCatalog {
    struct OptionSet: Equatable, Sendable {
        let options: [String]
        let defaultIndex: Int
    }

    private static let letterOrder: [String: String] = [
        "a": "à á â ä æ ã å ā",
        "e": "é è ê ë ē ė ę",
        "i": "î ï í ī į ì",
        "o": "ô ö ò ó œ ø ō õ",
        "u": "û ü ù ú ū",
        "y": "ÿ",
        "s": "ß ś š",
        "l": "ł",
        "z": "ž ź ż",
        "c": "ç ć č",
        "n": "ñ ń",
        "r": "ř",
        "t": "ť þ",
        "d": "ď ð",
        "g": "ğ",
        "k": "ķ",
        "w": "ŵ",
    ]

    private static let symbolOrder: [String: String] = [
        "0": "0 °",
        "-": "- – — •",
        "/": "/ \\",
        "$": "$ € £ ¥ ₩ ¢ ₽",
        "\"": "\" “ ” „ » «",
        ".": ". … ! ?",
        "?": "? ¿",
        "!": "! ¡",
        "'": "' ’ ‘ `",
        "&": "& §",
        "%": "% ‰",
        "=": "= ≠ ≈",
    ]

    static func options(for base: String, uppercase: Bool, preferPrimaryAccent: Bool = false) -> OptionSet? {
        let key = base.lowercased()
        let rawList: [String]
        if let letters = letterOrder[key] {
            rawList = [base.lowercased()] + letters.split(separator: " ").map(String.init)
        } else if let symbols = symbolOrder[key] {
            rawList = symbols.split(separator: " ").map(String.init)
        } else {
            return nil
        }
        guard rawList.count > 1 else { return nil }
        let formatted = uppercase ? rawList.map(upper) : rawList
        let defaultIdx = (preferPrimaryAccent && formatted.count > 1) ? 1 : 0
        return OptionSet(options: formatted, defaultIndex: defaultIdx)
    }

    static func upper(_ option: String) -> String {
        switch option {
        case "ß": "ẞ"
        case "ı": "İ"
        default: option.uppercased()
        }
    }
}
