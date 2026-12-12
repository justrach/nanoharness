import UIKit

/// Smart curly quotes, apostrophes, and em-dash conversion for prose text fields,
/// plus 1-to-1 curly-to-straight normalization so autocorrect indices always align with the host field.
nonisolated enum SmartPunctuation {
    static let openDouble = "\u{201C}"
    static let closeDouble = "\u{201D}"
    static let openSingle = "\u{2018}"
    static let closeSingle = "\u{2019}"
    static let apostrophe = "\u{2019}"
    static let emDash = "\u{2014}"

    /// Core clause-closing marks that attach directly to a preceding word without a leading space.
    static let clauseClosing: Set<Character> = [",", ".", "!", "?", ";", ":", ")"]

    /// Host traits default to `.default` (enabled) unless explicitly set to `.no`.
    static func isQuotesOn(_ type: UITextSmartQuotesType?) -> Bool {
        type == nil || type == .default || type == .yes
    }

    static func isDashesOn(_ type: UITextSmartDashesType?) -> Bool {
        type == nil || type == .default || type == .yes
    }

    /// Maps curly single and double quotes back to straight ASCII equivalents 1-to-1
    /// so UTF-16 character counts remain unchanged relative to the host text proxy.
    static func plain(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0x2018...0x201E).contains($0.value) }) else {
            return text
        }
        return String(text.map { character -> Character in
            switch character {
            case "\u{2018}", "\u{2019}", "\u{201A}": return "'"
            case "\u{201C}", "\u{201D}", "\u{201E}": return "\""
            default: return character
            }
        })
    }

    /// Returns true when a quote typed immediately after `previous` begins a new quoted span.
    static func opens(after previous: Character?) -> Bool {
        guard let previous else { return true }
        return previous.isWhitespace || "([{\u{201C}\u{2018}".contains(previous)
    }

    /// Curls straight single and double quotes using the immediately preceding character `previous`.
    static func curled(_ text: String, after previous: Character?) -> String {
        guard text.contains(where: { $0 == "'" || $0 == "\"" }) else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var last = previous
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            let piece: String
            switch character {
            case "'":
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                if characters.count > 1, last?.isLetter == true, next?.isLetter == true {
                    piece = apostrophe
                } else {
                    piece = opens(after: last) ? openSingle : closeSingle
                }
            case "\"":
                piece = opens(after: last) ? openDouble : closeDouble
            default:
                piece = String(character)
            }
            out += piece
            last = piece.last
        }
        return out
    }

    /// Returns true when `text` has an unclosed inline Markdown code backtick span.
    static func isInsideInlineCode(_ text: String) -> Bool {
        !text.filter { $0 == "`" }.count.isMultiple(of: 2)
    }
}
