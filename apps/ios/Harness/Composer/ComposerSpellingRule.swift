import UIKit

/// A second opinion for the chat editor. All candidates come from the
/// system dictionary. A suggestion changes the draft only when tapped.
enum ComposerSpellingRule {
    static func recommend(_ word: String, checker: UITextChecker, language: String) -> String? {
        guard (4...24).contains(word.utf8.count), word.utf8.allSatisfy(isLetter),
              word.dropFirst().allSatisfy(\.isLowercase) else { return nil }
        let lower = word.lowercased()
        func misspelling(_ value: String) -> NSRange {
            let full = NSRange(location: 0, length: value.utf16.count)
            return checker.rangeOfMisspelledWord(in: value, range: full, startingAt: 0,
                                                  wrap: false, language: language)
        }
        let bad = misspelling(lower)
        guard bad == NSRange(location: 0, length: lower.utf16.count),
              let guesses = checker.guesses(forWordRange: bad, in: lower, language: language) else { return nil }

        var seen = Set<String>()
        let candidates = guesses.filter {
            !$0.isEmpty && $0 != lower && $0.utf8.allSatisfy { (97...122).contains($0) }
                && seen.insert($0).inserted && misspelling($0).location == NSNotFound
        }
        guard let answer = ranked(lower, candidates: candidates) else { return nil }
        return word.first?.isUppercase == true ? answer.capitalized : answer
    }

    private static func isLetter(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) }

    /// A missing double or transposed pair can rank below a much more
    /// frequent word. Prefer a unique repair, keeping dictionary order on ties.
    static func ranked(_ word: String, candidates: [String]) -> String? {
        let source = Array(word.utf8)
        var doubles: [String] = []
        var swaps: [String] = []
        for guess in candidates {
            let target = Array(guess.utf8)
            let i = zip(source, target).prefix { $0 == $1 }.count
            guard i > 0 else { continue }
            if abs(source.count - target.count) == 1 {
                let (short, long) = source.count < target.count ? (source, target) : (target, source)
                if long[i] == long[i - 1], long.dropFirst(i + 1).elementsEqual(short.dropFirst(i)) {
                    doubles.append(guess)
                }
            } else if source.count == target.count, i + 1 < target.count,
                      source[i] == target[i + 1], source[i + 1] == target[i],
                      source.dropFirst(i + 2).elementsEqual(target.dropFirst(i + 2)) {
                swaps.append(guess)
            }
        }
        if doubles.count == 1 { return doubles.first }
        if swaps.count == 1 { return swaps.first }
        return candidates.first
    }
}
