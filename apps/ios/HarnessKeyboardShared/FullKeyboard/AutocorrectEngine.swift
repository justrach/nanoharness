import Foundation
import UIKit

nonisolated struct KeyboardSuggestion: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case keepLiteral
        case primary(autoReplace: Bool)
        case secondary
        case nextWord
        case swiped
        case revert
    }

    let displayText: String
    let replacement: String
    let kind: Kind

    var willAutoReplace: Bool {
        if case .primary(let auto) = kind { return auto }
        return false
    }
}

protocol KeyboardSpellChecking: AnyObject {
    func isWordValid(_ word: String) -> Bool
    func guesses(for word: String) -> [String]
    func completions(for prefix: String) -> [String]
}

final class UIKitSpellChecker: KeyboardSpellChecking {
    private let checker = UITextChecker()
    private let language = "en_US"

    func isWordValid(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        let ns = word as NSString
        let range = checker.rangeOfMisspelledWord(
            in: word,
            range: NSRange(location: 0, length: ns.length),
            startingAt: 0,
            wrap: false,
            language: language
        )
        return range.location == NSNotFound
    }

    func guesses(for word: String) -> [String] {
        guard !word.isEmpty else { return [] }
        let ns = word as NSString
        return checker.guesses(forWordRange: NSRange(location: 0, length: ns.length), in: word, language: language) ?? []
    }

    func completions(for prefix: String) -> [String] {
        guard !prefix.isEmpty else { return [] }
        let ns = prefix as NSString
        return checker.completions(forPartialWordRange: NSRange(location: 0, length: ns.length), in: prefix, language: language) ?? []
    }
}

/// Cautious autocorrect engine combining `UILexicon`, deterministic contractions &
/// transpositions, QWERTY spatial edit costs, lexicon frequency priors, code-identifier guards,
/// learned kept words, and revert-on-Backspace state.
@MainActor
final class AutocorrectEngine {
    struct AppliedCorrection: Equatable, Sendable {
        let original: String
        let corrected: String
        let anchor: String

        static let anchorTail = 64

        func isAtEnd(of before: String?) -> Bool {
            guard let before, before.hasSuffix(corrected) else { return false }
            if anchor.count < Self.anchorTail || before.count < Self.anchorTail {
                return before == anchor
            }
            return before.suffix(Self.anchorTail) == anchor.suffix(Self.anchorTail)
        }
    }

    var isEnabled = true

    private let checker: any KeyboardSpellChecking
    private let lexicon: SwipeLexicon
    let learnedWords: LearnedWordsStore
    let typingLearning: TypingLearningStore

    private var lexiconTerms: [String] = []
    private var lexiconShortcuts: [String: String] = [:]
    private var customTerms: Set<String> = []
    private var suppressedInSession: Set<String> = []
    private(set) var appliedCorrection: AppliedCorrection?

    init(
        checker: any KeyboardSpellChecking = UIKitSpellChecker(),
        lexicon: SwipeLexicon = .shared,
        learnedWords: LearnedWordsStore = .shared,
        typingLearning: TypingLearningStore = .shared
    ) {
        self.checker = checker
        self.lexicon = lexicon
        self.learnedWords = learnedWords
        self.typingLearning = typingLearning
    }

    func updateLexicon(terms: [String], shortcuts: [String: String]) {
        self.lexiconTerms = terms
        var lowerMap: [String: String] = [:]
        for (k, v) in shortcuts {
            lowerMap[k.lowercased()] = v
        }
        self.lexiconShortcuts = lowerMap
    }

    func setCustomVocabulary(_ words: [String]) {
        customTerms = Set(words.map { $0.lowercased() }.filter { !$0.isEmpty })
    }

    func suppressAndKeep(_ token: String) {
        let cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        suppressedInSession.insert(cleaned.lowercased())
        learnedWords.learnKept(cleaned)
    }

    func recordAppliedCorrection(original: String, corrected: String, textBeforeAfterReplacement: String) {
        appliedCorrection = AppliedCorrection(
            original: original,
            corrected: corrected,
            anchor: textBeforeAfterReplacement
        )
    }

    private static let revertDelimiters: Set<Character> = [" ", "\n", ".", ",", "!", "?", ";", ":", ")", "]"]

    func clearAppliedCorrectionIfMoved(beforeInput: String?) {
        guard let applied = appliedCorrection else { return }
        if applied.isAtEnd(of: beforeInput) {
            return
        }
        if let before = beforeInput,
           let last = before.last,
           Self.revertDelimiters.contains(last),
           applied.isAtEnd(of: String(before.dropLast())) {
            return
        }
        appliedCorrection = nil
    }

    func revertibleCorrection(beforeInput: String?) -> AppliedCorrection? {
        guard let applied = appliedCorrection, applied.isAtEnd(of: beforeInput) else { return nil }
        return applied
    }

    func consumeRevert() -> AppliedCorrection? {
        guard let current = appliedCorrection else { return nil }
        appliedCorrection = nil
        learnedWords.rejectCorrection(for: current.original)
        suppressedInSession.insert(current.original.lowercased())
        return current
    }

    // MARK: - Suggestions & Auto-Replacement

    func suggestions(
        beforeInput: String?,
        autocorrectionType: UITextAutocorrectionType? = nil,
        keyboardType: UIKeyboardType = .default,
        capitalizesNext: Bool = false,
        tokenTaps: [CGPoint?] = [],
        layout: KeyboardPlaneLayout? = nil,
        personalOffsets: [Character: CGVector] = [:]
    ) -> [KeyboardSuggestion] {
        guard isFieldEligible(autocorrectionType: autocorrectionType, keyboardType: keyboardType) else {
            return []
        }

        // Offer revert chip if cursor just backspaced right onto the end of an applied correction.
        if let revert = revertibleCorrection(beforeInput: beforeInput) {
            return [
                KeyboardSuggestion(
                    displayText: "“\(revert.original)”",
                    replacement: revert.original,
                    kind: .revert
                ),
            ]
        }

        let before = beforeInput ?? ""
        guard let token = Self.currentToken(in: before), !token.isEmpty else {
            return nextWordPredictions(before: before, capitalizesNext: capitalizesNext)
        }

        let lower = token.lowercased()
        if let shortcut = lexiconShortcuts[lower] {
            return [
                KeyboardSuggestion(displayText: "“\(token)”", replacement: token, kind: .keepLiteral),
                KeyboardSuggestion(displayText: shortcut, replacement: shortcut, kind: .primary(autoReplace: true)),
            ]
        }

        var slots: [KeyboardSuggestion] = []
        slots.append(KeyboardSuggestion(displayText: "“\(token)”", replacement: token, kind: .keepLiteral))

        let autoFix = isEnabled ? autoReplacement(
            for: token,
            in: before,
            autocorrectionType: autocorrectionType,
            keyboardType: keyboardType,
            tokenTaps: tokenTaps,
            layout: layout,
            personalOffsets: personalOffsets
        ) : nil
        var secondaryPool: [String] = []

        if let autoFix {
            slots.append(KeyboardSuggestion(displayText: autoFix, replacement: autoFix, kind: .primary(autoReplace: true)))
        } else if let suggestedContraction = Self.suggestOnlyContractions[lower] {
            let formatted = Self.matchCase(of: token, onto: suggestedContraction)
            slots.append(KeyboardSuggestion(displayText: formatted, replacement: formatted, kind: .primary(autoReplace: false)))
        }

        // Gather learned personal words + frequency-ranked lexicon prefix completions + UIKit completions.
        for personal in typingLearning.frequentPersonalWords(matching: token, limit: 3)
        where personal.caseInsensitiveCompare(token) != .orderedSame {
            let formatted = Self.matchCase(of: token, onto: personal)
            if !containsCandidate(formatted, in: slots, or: secondaryPool) {
                secondaryPool.append(formatted)
            }
        }
        for comp in lexicon.prefixCompletions(for: token, limit: 4) where comp.caseInsensitiveCompare(token) != .orderedSame {
            let formatted = Self.matchCase(of: token, onto: comp)
            if !containsCandidate(formatted, in: slots, or: secondaryPool) {
                secondaryPool.append(formatted)
            }
        }
        if secondaryPool.count < 3 {
            for comp in checker.completions(for: token).prefix(4) where comp.caseInsensitiveCompare(token) != .orderedSame {
                let formatted = Self.matchCase(of: token, onto: comp)
                if !containsCandidate(formatted, in: slots, or: secondaryPool) {
                    secondaryPool.append(formatted)
                }
            }
        }
        if let autoFix {
            for guess in spatialGuesses(
                for: token,
                tokenTaps: tokenTaps,
                layout: layout,
                personalOffsets: personalOffsets
            ).prefix(3) where guess.caseInsensitiveCompare(autoFix) != .orderedSame {
                if !containsCandidate(guess, in: slots, or: secondaryPool) {
                    secondaryPool.append(guess)
                }
            }
        }

        for cand in secondaryPool where slots.count < 3 {
            let kind: KeyboardSuggestion.Kind = (slots.count == 1) ? .primary(autoReplace: false) : .secondary
            slots.append(KeyboardSuggestion(displayText: cand, replacement: cand, kind: kind))
        }

        return Array(slots.prefix(3))
    }

    func autoReplacement(
        for token: String,
        in beforeInput: String,
        autocorrectionType: UITextAutocorrectionType? = nil,
        keyboardType: UIKeyboardType = .default,
        tokenTaps: [CGPoint?] = [],
        layout: KeyboardPlaneLayout? = nil,
        personalOffsets: [Character: CGVector] = [:]
    ) -> String? {
        guard isEnabled,
              isFieldEligible(autocorrectionType: autocorrectionType, keyboardType: keyboardType),
              !token.isEmpty else {
            return nil
        }

        let lower = token.lowercased()
        if let shortcut = lexiconShortcuts[lower] {
            return shortcut
        }

        guard Self.isWordStandingAlone(token, in: beforeInput) else {
            return nil
        }

        if suppressedInSession.contains(lower)
            || learnedWords.containsKept(lower)
            || learnedWords.isRejected(lower)
            || customTerms.contains(lower)
            || lexiconTerms.contains(where: { $0.lowercased() == lower }) {
            return nil
        }

        // Preserve camelCase / PascalCase identifiers (`SwiftUI`, `CodeGraff`, `iOS`) and short ALL-CAPS acronyms (`API`, `PR`, `GPU`).
        let isAllCaps = token.count >= 2 && token == token.uppercased() && token != token.lowercased()
        let hasInternalCaps = token.dropFirst().contains(where: \.isUppercase) && !isAllCaps
        if hasInternalCaps {
            return nil
        }

        if let fixed = Self.unambiguousFixes[lower] {
            if isAllCaps && token.count < 3 { return nil }
            let cased = Self.matchCase(of: token, onto: fixed)
            return cased == token ? nil : cased
        }

        if let learned = typingLearning.learnedFix(for: lower) {
            if isAllCaps && token.count < 3 { return nil }
            let cased = Self.matchCase(of: token, onto: learned)
            return cased == token ? nil : cased
        }

        if isAllCaps || token.count < 2 {
            return nil
        }

        // Leave valid English words intact (including lexicon words, dictionary words, or intentional TitleCase names).
        if knowsAsValidWord(token) {
            return nil
        }
        if token.first?.isUppercase == true && !Self.startsSentence(before: beforeInput, token: token) {
            return nil
        }

        if let best = spatialGuesses(
            for: token,
            tokenTaps: tokenTaps,
            layout: layout,
            personalOffsets: personalOffsets
        ).first {
            let result = Self.matchCase(of: token, onto: best)
            if result != token {
                return result
            }
        }

        if let split = missedSpaceSplit(for: lower, tokenTaps: tokenTaps, layout: layout) {
            let result = Self.matchCase(of: token, onto: split)
            return result == token ? nil : result
        }
        return nil
    }

    // MARK: - Spatial Ranking & Helpers

    private func knowsAsValidWord(_ token: String) -> Bool {
        let lower = token.lowercased()
        if lexicon.contains(lower) { return true }
        return checker.isWordValid(token) || checker.isWordValid(lower)
    }

    private func spatialGuesses(
        for token: String,
        tokenTaps: [CGPoint?] = [],
        layout: KeyboardPlaneLayout? = nil,
        personalOffsets: [Character: CGVector] = [:]
    ) -> [String] {
        let lower = token.lowercased()
        guard let first = lower.first else { return [] }
        let lowerChars = Array(lower)
        let hasSpatialTaps = layout != nil && tokenTaps.count == lowerChars.count

        var candidateSet: Set<String> = []
        var firstLetters: [Character] = [first]
        for (ch, _) in Self.qwertyCoords where ch != first && Self.areAdjacentKeys(ch, first) {
            firstLetters.append(ch)
        }

        func scoreCandidate(_ candidate: String, baseEditCost: Double, freqCost: Double) -> Double? {
            var spatialAdjustment = 0.0
            if hasSpatialTaps, let layout {
                let candChars = Array(candidate)
                if candChars.count == lowerChars.count {
                    let delta = Self.spatialTapDelta(
                        from: lowerChars,
                        to: candChars,
                        tokenTaps: tokenTaps,
                        layout: layout,
                        personalOffsets: personalOffsets
                    )
                    if !personalOffsets.isEmpty {
                        let stockDelta = Self.spatialTapDelta(
                            from: lowerChars,
                            to: candChars,
                            tokenTaps: tokenTaps,
                            layout: layout,
                            personalOffsets: [:]
                        )
                        if stockDelta > 2.5 {
                            return nil
                        }
                    }
                    spatialAdjustment = delta * 0.45
                }
            }
            return baseEditCost * 2.25 + freqCost * 0.35 + spatialAdjustment
        }

        var scored: [(word: String, cost: Double)] = []
        for entry in lexicon.candidates(forLength: lower.count, firstLetters: firstLetters) {
            guard candidateSet.insert(entry.word).inserted else { continue }
            guard let editCost = Self.singleEditKeyboardCost(from: lower, to: entry.word) else { continue }
            guard let score = scoreCandidate(entry.word, baseEditCost: editCost, freqCost: Double(entry.freqCost)) else { continue }
            scored.append((entry.word, score))
        }

        for guess in checker.guesses(for: token) {
            let gLower = guess.lowercased()
            guard !gLower.contains(" "), candidateSet.insert(gLower).inserted else { continue }
            guard let editCost = Self.singleEditKeyboardCost(from: lower, to: gLower) else { continue }
            let freqCost = Double(lexicon.entry(for: gLower)?.freqCost ?? 4.8)
            guard let score = scoreCandidate(gLower, baseEditCost: editCost, freqCost: freqCost) else { continue }
            scored.append((gLower, score))
        }

        if scored.isEmpty && lower.count >= 5 {
            for guess in checker.guesses(for: token).prefix(3) {
                let gLower = guess.lowercased()
                guard !gLower.contains(" "),
                      candidateSet.insert(gLower).inserted,
                      let entry = lexicon.entry(for: gLower),
                      entry.rank < 8000,
                      let dist = Self.boundedDamerauLevenshtein(from: lower, to: gLower, maxDistance: 2) else {
                    continue
                }
                let cost = Double(dist) * 2.4 + Double(entry.freqCost) * 0.35
                scored.append((gLower, cost))
            }
        }

        scored.sort {
            if abs($0.cost - $1.cost) > 0.001 { return $0.cost < $1.cost }
            return $0.word < $1.word
        }
        return scored.map(\.word)
    }

    private func missedSpaceSplit(for lower: String, tokenTaps: [CGPoint?], layout: KeyboardPlaneLayout?) -> String? {
        guard lower.count >= 4, lower.allSatisfy({ $0 >= "a" && $0 <= "z" }) else {
            return nil
        }

        func splitPiece(_ word: String) -> (display: String, freqCost: Double)? {
            if word == "i" { return ("I", 1.8) }
            if word == "a" { return ("a", 1.5) }
            if word == "im" { return ("I'm", 2.6) }
            guard word.count >= 2, let entry = lexicon.entry(for: word), entry.rank < 4500 else {
                return nil
            }
            return (word, Double(entry.freqCost))
        }

        let chars = Array(lower)
        let n = chars.count
        var best: (text: String, cost: Double)?

        for k in 1..<n {
            let leftStr = String(chars[0..<k])
            let rightStr = String(chars[k..<n])
            guard leftStr.count >= 2 || rightStr.count >= 3,
                  let left = splitPiece(leftStr),
                  let right = splitPiece(rightStr) else {
                continue
            }
            let cost = left.freqCost + right.freqCost + 2.8
            if cost <= 9.2 && (best == nil || cost < best!.cost) {
                best = ("\(left.display) \(right.display)", cost)
            }
        }

        if let layout, tokenTaps.count == n {
            let spaceItem = layout.key(for: .space)
            let bottomRowY = layout.letterCenters["b"]?.y ?? layout.keysFrame.maxY
            for k in 1..<(n - 1) {
                let ch = chars[k]
                guard "cvbnm".contains(ch), let tap = tokenTaps[k] else { continue }
                let leftStr = String(chars[0..<k])
                let rightStr = String(chars[(k + 1)..<n])
                guard leftStr.count >= 2 || rightStr.count >= 2,
                      let left = splitPiece(leftStr),
                      let right = splitPiece(rightStr) else {
                    continue
                }
                let nearSpace: Bool
                if let spaceItem {
                    nearSpace = tap.y >= spaceItem.frame.minY - layout.keyPitch.height * 0.55
                } else {
                    nearSpace = tap.y >= bottomRowY
                }
                guard nearSpace else { continue }
                let cost = left.freqCost + right.freqCost + 2.0
                if cost <= 9.2 && (best == nil || cost < best!.cost) {
                    best = ("\(left.display) \(right.display)", cost)
                }
            }
        }

        return best?.text
    }

    private static func spatialTapDelta(
        from source: [Character],
        to target: [Character],
        tokenTaps: [CGPoint?],
        layout: KeyboardPlaneLayout,
        personalOffsets: [Character: CGVector]
    ) -> Double {
        guard source.count == target.count, tokenTaps.count == source.count else { return 0 }
        var delta = 0.0
        for i in source.indices where source[i] != target[i] {
            guard let tap = tokenTaps[i],
                  let candCost = DynamicKeyTargeting.spatialTapCost(tap: tap, letter: target[i], layout: layout, personalOffsets: personalOffsets),
                  let typedCost = DynamicKeyTargeting.spatialTapCost(tap: tap, letter: source[i], layout: layout, personalOffsets: personalOffsets) else {
                continue
            }
            delta += candCost - typedCost
        }
        return delta
    }

    private func isFieldEligible(autocorrectionType: UITextAutocorrectionType?, keyboardType: UIKeyboardType) -> Bool {
        if autocorrectionType == .no { return false }
        switch keyboardType {
        case .URL, .emailAddress, .webSearch, .asciiCapableNumberPad, .numberPad, .phonePad, .decimalPad:
            return false
        default:
            return true
        }
    }

    private func containsCandidate(_ text: String, in existing: [KeyboardSuggestion], or pool: [String]) -> Bool {
        if existing.contains(where: { $0.replacement.caseInsensitiveCompare(text) == .orderedSame }) {
            return true
        }
        return pool.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame })
    }

    private func nextWordPredictions(before: String, capitalizesNext: Bool) -> [KeyboardSuggestion] {
        let trimmed = before.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawList: [String]
        if trimmed.isEmpty || trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") || before.hasSuffix("\n") {
            rawList = ["I", "The", "Thanks"]
        } else if let prev = Self.previousCompletedWord(in: before) {
            var merged: [String] = typingLearning.nextWords(after: prev, limit: 3)
            for fallback in Self.nextWordBigrams[prev] ?? ["the", "to", "and"]
            where !merged.contains(where: { $0.caseInsensitiveCompare(fallback) == .orderedSame }) {
                merged.append(fallback)
            }
            rawList = Array(merged.prefix(3))
        } else {
            rawList = ["the", "to", "and"]
        }

        return rawList.enumerated().map { idx, word in
            let final = capitalizesNext && word.first?.isLowercase == true
                ? word.prefix(1).uppercased() + word.dropFirst()
                : word
            return KeyboardSuggestion(
                displayText: final,
                replacement: final,
                kind: idx == 0 ? .nextWord : .secondary
            )
        }
    }

    // MARK: - Static Text & Distance Rules

    static func currentToken(in before: String) -> String? {
        guard !before.isEmpty else { return nil }
        var chars: [Character] = []
        var idx = before.endIndex
        while idx > before.startIndex {
            idx = before.index(before: idx)
            let ch = before[idx]
            if ch.isLetter || ch == "'" || ch == "’" {
                chars.append(ch)
            } else {
                break
            }
        }
        guard !chars.isEmpty else { return nil }
        return String(chars.reversed())
    }

    static func isWordStandingAlone(_ token: String, in before: String) -> Bool {
        guard before.hasSuffix(token) else { return false }
        let prefix = before.dropLast(token.count)
        guard let prev = prefix.last else { return true }
        // Never rewrite code identifiers, paths, handles, emails, or numbers (e.g. `src/teh`, `@foo`, `foo_bar`, `a.b`, `v1x`).
        if "./@#_-:\\".contains(prev) || prev.isNumber {
            return false
        }
        return prev.isWhitespace || "([{\"'“‘".contains(prev)
    }

    static func startsSentence(before: String, token: String) -> Bool {
        let prefix = before.hasSuffix(token) ? before.dropLast(token.count) : Substring(before)
        let trimmed = prefix.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") || prefix.hasSuffix("\n")
    }

    static func previousCompletedWord(in before: String) -> String? {
        guard before.last?.isWhitespace == true else { return nil }
        let stripped = before.trimmingCharacters(in: .whitespaces)
        guard !stripped.isEmpty else { return nil }
        return currentToken(in: stripped)?.lowercased()
    }

    static func matchCase(of typed: String, onto target: String) -> String {
        guard !typed.isEmpty, !target.isEmpty else { return target }
        if typed.count >= 2 && typed == typed.uppercased() && typed != typed.lowercased() {
            return target.uppercased()
        }
        if typed.first?.isUppercase == true && !target.contains("'") {
            return target.prefix(1).uppercased() + target.dropFirst()
        }
        if typed.first?.isUppercase == true, target.first?.isLowercase == true {
            return target.prefix(1).uppercased() + target.dropFirst()
        }
        return target
    }

    /// Weighted Damerau-Levenshtein single-edit cost based on QWERTY key proximity.
    nonisolated static func singleEditKeyboardCost(from source: String, to target: String) -> Double? {
        if source == target { return 0 }
        let s = Array(source)
        let t = Array(target)
        let ds = s.count - t.count
        guard abs(ds) <= 1 else { return nil }

        if ds == 0 {
            var diffs: [Int] = []
            for i in 0..<s.count where s[i] != t[i] {
                diffs.append(i)
                if diffs.count > 2 { return nil }
            }
            if diffs.count == 1 {
                let i = diffs[0]
                return areAdjacentKeys(s[i], t[i]) ? 0.65 : 1.15
            }
            if diffs.count == 2,
               diffs[1] == diffs[0] + 1,
               s[diffs[0]] == t[diffs[1]],
               s[diffs[1]] == t[diffs[0]] {
                return 0.60
            }
            return nil
        }

        let (shorter, longer) = s.count < t.count ? (s, t) : (t, s)
        var i = 0
        var j = 0
        var skipped: Int?
        while i < shorter.count && j < longer.count {
            if shorter[i] == longer[j] {
                i += 1
                j += 1
            } else if skipped == nil {
                skipped = j
                j += 1
            } else {
                return nil
            }
        }
        let extraIdx = skipped ?? (longer.count - 1)
        let ch = longer[extraIdx]
        let leftAdj = extraIdx > 0 && areAdjacentKeys(ch, longer[extraIdx - 1])
        let rightAdj = extraIdx + 1 < longer.count && areAdjacentKeys(ch, longer[extraIdx + 1])
        return (leftAdj || rightAdj) ? 0.70 : 0.90
    }

    nonisolated static func boundedDamerauLevenshtein(
        from source: String,
        to target: String,
        maxDistance: Int = 2
    ) -> Int? {
        if source == target { return 0 }
        let s = Array(source)
        let t = Array(target)
        let n = s.count
        let m = t.count
        if abs(n - m) > maxDistance { return nil }
        if n == 0 { return m <= maxDistance ? m : nil }
        if m == 0 { return n <= maxDistance ? n : nil }

        let inf = maxDistance + 1
        var dp = Array(repeating: Array(repeating: inf, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = i }
        for j in 0...m { dp[0][j] = j }

        for i in 1...n {
            var rowMin = inf
            for j in 1...m {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                var val = min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
                if i > 1, j > 1, s[i - 1] == t[j - 2], s[i - 2] == t[j - 1] {
                    val = min(val, dp[i - 2][j - 2] + 1)
                }
                dp[i][j] = val
                if val < rowMin { rowMin = val }
            }
            if rowMin > maxDistance {
                // Early exit only safe when future bands stay outside; keep exact OSA check via final bound.
            }
        }
        return dp[n][m] <= maxDistance ? dp[n][m] : nil
    }

    nonisolated static func areAdjacentKeys(_ a: Character, _ b: Character) -> Bool {
        guard let pa = qwertyCoords[a], let pb = qwertyCoords[b] else { return false }
        return hypot(pa.x - pb.x, pa.y - pb.y) <= 1.65
    }

    private nonisolated static let qwertyCoords: [Character: (x: Double, y: Double)] = {
        let rows: [(Int, Double, String)] = [
            (0, 0.0, "qwertyuiop"),
            (1, 0.5, "asdfghjkl"),
            (2, 1.5, "zxcvbnm"),
        ]
        var map: [Character: (x: Double, y: Double)] = [:]
        for (rowIdx, offset, chars) in rows {
            for (colIdx, ch) in chars.enumerated() {
                map[ch] = (x: offset + Double(colIdx), y: Double(rowIdx))
            }
        }
        return map
    }()

    static let unambiguousFixes: [String: String] = [
        "i": "I",
        "im": "I'm",
        "ive": "I've",
        "dont": "don't",
        "cant": "can't",
        "wont": "won't",
        "didnt": "didn't",
        "doesnt": "doesn't",
        "isnt": "isn't",
        "arent": "aren't",
        "wasnt": "wasn't",
        "werent": "weren't",
        "hasnt": "hasn't",
        "havent": "haven't",
        "hadnt": "hadn't",
        "wouldnt": "wouldn't",
        "couldnt": "couldn't",
        "shouldnt": "shouldn't",
        "youre": "you're",
        "youve": "you've",
        "youll": "you'll",
        "youd": "you'd",
        "theyre": "they're",
        "theyve": "they've",
        "theyll": "they'll",
        "theyd": "they'd",
        "weve": "we've",
        "thats": "that's",
        "whats": "what's",
        "whos": "who's",
        "theres": "there's",
        "heres": "here's",
        "lets": "let's",
        "aint": "ain't",
        "teh": "the",
        "hte": "the",
        "adn": "and",
        "nad": "and",
        "taht": "that",
        "tht": "that",
        "thier": "their",
        "recieve": "receive",
        "beleive": "believe",
        "seperate": "separate",
        "definately": "definitely",
        "occured": "occurred",
        "untill": "until",
        "wierd": "weird",
        "becuase": "because",
        "becasue": "because",
        "becouse": "because",
        "jsut": "just",
        "knwo": "know",
        "waht": "what",
        "wiht": "with",
        "htis": "this",
        "thsi": "this",
        "abotu": "about",
        "coudl": "could",
        "coud": "could",
        "woudl": "would",
        "woud": "would",
        "shoudl": "should",
        "shoud": "should",
        "hvae": "have",
        "ahve": "have",
        "yuor": "your",
        "yuo": "you",
        "fo": "of",
        "ot": "to",
        "whihc": "which",
        "peopel": "people",
        "realy": "really",
        "alot": "a lot",
        "probly": "probably",
        "tommorow": "tomorrow",
        "tomorow": "tomorrow",
        "langauge": "language",
        "keybaord": "keyboard",
        "somethign": "something",
        "everythign": "everything",
        "anythign": "anything",
        "shouldve": "should've",
        "wouldve": "would've",
        "couldve": "could've",
        "mightve": "might've",
        "mustve": "must've",
        "yall": "y'all",
        "definitly": "definitely",
        "probaly": "probably",
        "absolutly": "absolutely",
        "diffrent": "different",
        "buisness": "business",
        "enviroment": "environment",
        "goverment": "government",
        "neccessary": "necessary",
        "recomend": "recommend",
        "succesful": "successful",
        "writting": "writing",
        "actully": "actually",
        "immediatly": "immediately",
        "seperately": "separately",
    ]

    static let suggestOnlyContractions: [String: String] = [
        "id": "I'd",
        "ill": "I'll",
        "hell": "he'll",
        "shell": "she'll",
        "well": "we'll",
        "were": "we're",
        "wed": "we'd",
        "its": "it's",
        "hes": "he's",
        "shes": "she's",
    ]

    nonisolated static func fallbackBigrams(after word: String) -> [String] {
        nextWordBigrams[word.lowercased()] ?? []
    }

    private nonisolated static let nextWordBigrams: [String: [String]] = [
        "i": ["am", "think", "can"],
        "i'm": ["not", "sure", "on"],
        "i'll": ["be", "let", "check"],
        "i've": ["been", "got", "seen"],
        "thank": ["you", "heavens", "goodness"],
        "thanks": ["for", "a", "so"],
        "in": ["the", "a", "this"],
        "on": ["the", "my", "it"],
        "to": ["be", "the", "do"],
        "it": ["is", "was", "will"],
        "it's": ["not", "a", "been"],
        "we": ["are", "can", "will"],
        "we're": ["on", "going", "ready"],
        "you": ["can", "are", "know"],
        "you're": ["right", "welcome", "good"],
        "see": ["you", "the", "what"],
        "good": ["morning", "idea", "luck"],
        "for": ["the", "a", "you"],
        "at": ["the", "least", "all"],
        "how": ["are", "to", "much"],
        "can": ["you", "i", "we"],
        "could": ["you", "be", "not"],
        "would": ["you", "be", "love"],
        "should": ["be", "we", "i"],
        "will": ["be", "do", "you"],
        "do": ["you", "not", "it"],
        "did": ["you", "not", "it"],
        "don't": ["know", "think", "worry"],
        "have": ["a", "to", "you"],
        "has": ["to", "been", "a"],
        "had": ["to", "a", "been"],
        "are": ["you", "we", "they"],
        "is": ["it", "the", "that"],
        "was": ["it", "just", "the"],
        "be": ["there", "able", "back"],
        "let": ["me", "us", "know"],
        "let's": ["go", "do", "see"],
        "make": ["sure", "it", "sense"],
        "need": ["to", "a", "anything"],
        "want": ["to", "me", "some"],
        "going": ["to", "back", "now"],
        "just": ["wanted", "a", "checking"],
        "please": ["let", "check", "send"],
        "sounds": ["good", "great", "like"],
        "looks": ["good", "great", "like"],
        "not": ["sure", "yet", "really"],
        "of": ["the", "course", "us"],
        "with": ["the", "you", "me"],
        "from": ["the", "my", "home"],
        "this": ["is", "week", "morning"],
        "that": ["is", "sounds", "was"],
        "what": ["do", "time", "about"],
        "where": ["are", "did", "is"],
        "when": ["you", "did", "we"],
        "why": ["not", "did", "is"],
        "if": ["you", "we", "it"],
        "so": ["much", "good", "we"],
        "but": ["i", "it", "not"],
        "and": ["i", "the", "then"],
        "or": ["not", "maybe", "something"],
        "about": ["the", "it", "this"],
        "all": ["the", "good", "right"],
        "my": ["phone", "way", "bad"],
        "your": ["time", "help", "code"],
        "our": ["team", "plan", "build"],
        "their": ["own", "team", "work"],
        "there": ["is", "are", "yet"],
        "here": ["is", "are", "now"],
        "very": ["good", "much", "nice"],
        "pretty": ["good", "sure", "much"],
        "really": ["good", "appreciate", "nice"],
        "too": ["much", "bad", "late"],
        "much": ["better", "faster", "more"],
        "a": ["lot", "few", "little"],
        "the": ["same", "best", "first"],
        "no": ["worries", "problem", "way"],
        "yes": ["please", "sure", "definitely"],
        "hey": ["there", "how", "quick"],
        "hi": ["there", "everyone", "how"],
        "hello": ["there", "world", "everyone"],
        "sorry": ["for", "about", "i"],
        "sure": ["thing", "about", "if"],
    ]
}
