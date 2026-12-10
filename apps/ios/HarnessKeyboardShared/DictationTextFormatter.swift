import Foundation

struct DictationReplacementRule: Equatable, Sendable {
    let from: String
    let to: String
}

enum DictationTextFormatter {
    private static let whisperSounds: Set<String> = [
        "music", "silence", "blank_audio", "blank audio", "inaudible", "applause",
        "laughter", "laughs", "laughing", "sighs", "sigh", "coughs", "coughing",
        "noise", "background noise", "no audio", "no speech", "breathing",
        "clears throat", "static", "beep", "speaking in foreign language",
        "foreign", "wind", "typing", "keyboard clicking", "click", "clicking",
    ]

    static func tidy(_ raw: String) -> String {
        var out = ""
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "[" || c == "(" || c == "*", let consumed = directionLength(chars, from: i) {
                i += consumed
                continue
            }
            if c.isWhitespace || c.isNewline {
                if !out.isEmpty && out.last != " " {
                    out.append(" ")
                }
            } else {
                out.append(c)
            }
            i += 1
        }
        while out.last == " " {
            out.removeLast()
        }
        let hasWordChar = out.contains { $0.isLetter || $0.isNumber }
        return hasWordChar ? out : ""
    }

    private static func directionLength(_ chars: [Character], from start: Int) -> Int? {
        let open = chars[start]
        let close: Character = open == "[" ? "]" : (open == "(" ? ")" : "*")
        var j = start + 1
        while j < chars.count && chars[j] != close {
            j += 1
        }
        guard j < chars.count else { return nil }
        let inside = String(chars[(start + 1)..<j]).trimmingCharacters(in: .whitespaces)
        guard !inside.isEmpty && inside.count <= 40 else { return nil }
        if open == "[" { return (j - start) + 1 }
        return whisperSounds.contains(inside.lowercased()) ? (j - start) + 1 : nil
    }

    static func parseReplacements(_ raw: String) -> [DictationReplacementRule] {
        let parts = raw.split { $0 == "\n" || $0 == "\r" || $0 == ";" }
        var rules: [DictationReplacementRule] = []
        for part in parts {
            guard let range = part.range(of: "=>") else { continue }
            let from = String(part[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            guard !from.isEmpty else { continue }
            let to = String(part[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            rules.append(DictationReplacementRule(from: from, to: to))
        }
        return rules
    }

    static func applyReplacements(_ text: String, rules: [DictationReplacementRule]) -> String {
        guard !rules.isEmpty, !text.isEmpty else { return text }
        let chars = Array(text)
        let ruleChars = rules.map { (rule: $0, from: Array($0.from)) }
        var out: [Character] = []
        var i = 0
        while i < chars.count {
            if i == 0 || !isWordChar(chars[i - 1]) {
                if let match = longestMatch(chars, at: i, rules: ruleChars) {
                    if match.rule.to.isEmpty {
                        if out.last == " " { out.removeLast() }
                        i += match.from.count
                        let last = out.last ?? "."
                        let opensSentence = last == "." || last == "!" || last == "?"
                        if i < chars.count && chars[i] == "," && (opensSentence || last == "," || last == ";" || last == ":") {
                            i += 1
                        }
                        if out.isEmpty {
                            while i < chars.count && chars[i] == " " { i += 1 }
                        }
                        if opensSentence {
                            var j = i
                            while j < chars.count && chars[j] == " " { j += 1 }
                            if j < chars.count && chars[j].isLowercase {
                                out.append(contentsOf: chars[i..<j])
                                out.append(contentsOf: chars[j].uppercased())
                                i = j + 1
                            }
                        }
                        continue
                    } else {
                        out.append(contentsOf: match.rule.to)
                        i += match.from.count
                        continue
                    }
                }
            }
            out.append(chars[i])
            i += 1
        }
        return String(out)
    }

    private static func longestMatch(
        _ chars: [Character],
        at index: Int,
        rules: [(rule: DictationReplacementRule, from: [Character])]
    ) -> (rule: DictationReplacementRule, from: [Character])? {
        var best: (rule: DictationReplacementRule, from: [Character])?
        for candidate in rules {
            let count = candidate.from.count
            guard count > 0, index + count <= chars.count else { continue }
            var matches = true
            for k in 0..<count {
                if chars[index + k].lowercased() != candidate.from[k].lowercased() {
                    matches = false
                    break
                }
            }
            guard matches else { continue }
            if index + count < chars.count,
               isWordChar(chars[index + count]),
               isWordChar(candidate.from[count - 1]) {
                continue
            }
            if best == nil || count > best!.from.count {
                best = candidate
            }
        }
        return best
    }

    private static func isWordChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "'"
    }

    static func withoutFinalPeriod(_ text: String) -> String {
        if text.hasSuffix("...") || text.hasSuffix("…") {
            return text
        }
        var result = text
        while let last = result.last, last == "." || last == "," || last == ";" || last == ":" {
            result.removeLast()
        }
        return result
    }

    static func formatForInsertion(
        raw: String,
        settings: KeyboardDictationSettings,
        beforeCursor: String?,
        appendSmartLeadingSpace: Bool = true
    ) -> String {
        var text = tidy(raw)
        guard !text.isEmpty else { return "" }

        let rules = parseReplacements(settings.replacements)
        if !rules.isEmpty {
            text = applyReplacements(text, rules: rules)
        }
        if settings.lowercase {
            text = text.lowercased()
        }
        if settings.stripFinalPeriod {
            text = withoutFinalPeriod(text)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        if appendSmartLeadingSpace, let before = beforeCursor, let prevLast = before.last, let nextFirst = text.first {
            let openBrackets: Set<Character> = ["(", "[", "{", "\"", "'", "“", "‘"]
            let closingPunct: Set<Character> = [",", ".", "?", "!", ";", ":", ")", "]", "}"]
            if !prevLast.isWhitespace && !prevLast.isNewline && !openBrackets.contains(prevLast) && !closingPunct.contains(nextFirst) {
                return " " + text
            }
        }
        return text
    }
}
