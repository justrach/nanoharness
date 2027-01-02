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
        case emoji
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
    private let cacheLimit = 256
    private var validCache: [String: Bool] = [:]
    private var guessCache: [String: [String]] = [:]
    private var completionCache: [String: [String]] = [:]
    private(set) var uncachedLookups = 0

    func isWordValid(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        if let cached = validCache[word] { return cached }
        uncachedLookups += 1
        let ns = word as NSString
        let range = checker.rangeOfMisspelledWord(
            in: word,
            range: NSRange(location: 0, length: ns.length),
            startingAt: 0,
            wrap: false,
            language: language
        )
        let valid = range.location == NSNotFound
        remember(&validCache, key: word, value: valid)
        return valid
    }

    func guesses(for word: String) -> [String] {
        guard !word.isEmpty else { return [] }
        if let cached = guessCache[word] { return cached }
        uncachedLookups += 1
        let ns = word as NSString
        let guesses = checker.guesses(forWordRange: NSRange(location: 0, length: ns.length), in: word, language: language) ?? []
        remember(&guessCache, key: word, value: guesses)
        return guesses
    }

    func completions(for prefix: String) -> [String] {
        guard !prefix.isEmpty else { return [] }
        if let cached = completionCache[prefix] { return cached }
        uncachedLookups += 1
        let ns = prefix as NSString
        let completions = checker.completions(forPartialWordRange: NSRange(location: 0, length: ns.length), in: prefix, language: language) ?? []
        remember(&completionCache, key: prefix, value: completions)
        return completions
    }

    private func remember<Value>(_ cache: inout [String: Value], key: String, value: Value) {
        if cache.count >= cacheLimit {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = value
    }
}

/// Cautious autocorrect engine combining `UILexicon`, deterministic contractions, canonical
/// mixed-case spellings, contextual bigram scoring, QWERTY spatial & multi-edit decoding,
/// repeated-letter collapse, profanity guards, learned preferences, and revert state.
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
    var emojiSuggestionsEnabled = true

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
            lowerMap[SmartPunctuation.plain(k).lowercased()] = v
        }
        self.lexiconShortcuts = lowerMap
    }

    func setCustomVocabulary(_ words: [String]) {
        customTerms = Set(words.map { SmartPunctuation.plain($0).lowercased() }.filter { !$0.isEmpty })
    }

    func isTermProtected(_ token: String) -> Bool {
        let lower = SmartPunctuation.plain(token).lowercased()
        return suppressedInSession.contains(lower)
            || learnedWords.containsKept(lower)
            || learnedWords.isRejected(lower)
            || customTerms.contains(lower)
            || lexiconTerms.contains(where: { SmartPunctuation.plain($0).lowercased() == lower })
            || AutocorrectContextRules.expressiveAllowlist.contains(lower)
    }

    func suppressAndKeep(_ token: String) {
        let cleaned = SmartPunctuation.plain(token).trimmingCharacters(in: .whitespacesAndNewlines)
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

    func clearAppliedCorrection() {
        appliedCorrection = nil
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

    func postDelimiterRevertibleCorrection(beforeInput: String?) -> (applied: AppliedCorrection, delimiter: Character)? {
        guard let applied = appliedCorrection,
              let before = beforeInput,
              let last = before.last,
              Self.revertDelimiters.contains(last),
              applied.isAtEnd(of: String(before.dropLast())) else {
            return nil
        }
        return (applied, last)
    }

    func consumeRevert() -> AppliedCorrection? {
        guard let current = appliedCorrection else { return nil }
        appliedCorrection = nil
        let plainOriginal = SmartPunctuation.plain(current.original)
        learnedWords.rejectCorrection(for: plainOriginal)
        suppressedInSession.insert(plainOriginal.lowercased())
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
            let predictions = nextWordPredictions(before: before, capitalizesNext: capitalizesNext)
            if let postRevert = postDelimiterRevertibleCorrection(beforeInput: before) {
                var combined = [
                    KeyboardSuggestion(
                        displayText: "“\(postRevert.applied.original)”",
                        replacement: postRevert.applied.original,
                        kind: .revert
                    ),
                ]
                for pred in predictions where combined.count < 3 {
                    combined.append(pred)
                }
                return combined
            }
            return predictions
        }

        let plainToken = SmartPunctuation.plain(token)
        let plainBefore = SmartPunctuation.plain(before)
        let lower = plainToken.lowercased()
        let prevWord = Self.previousWord(in: plainBefore, beforeToken: plainToken)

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
            let formatted = Self.matchCase(of: plainToken, onto: suggestedContraction)
            slots.append(KeyboardSuggestion(displayText: formatted, replacement: formatted, kind: .primary(autoReplace: false)))
        }

        // Gather learned personal words + frequency-ranked lexicon prefix completions + UIKit completions.
        for personal in typingLearning.frequentPersonalWords(matching: plainToken, limit: 3)
        where personal.caseInsensitiveCompare(plainToken) != .orderedSame {
            let formatted = Self.matchCase(of: plainToken, onto: personal)
            if !containsCandidate(formatted, in: slots, or: secondaryPool) {
                secondaryPool.append(formatted)
            }
        }
        for comp in lexicon.prefixCompletions(for: plainToken, limit: 4)
        where comp.caseInsensitiveCompare(plainToken) != .orderedSame
            && !AutocorrectContextRules.neverAutoSuggest.contains(comp.lowercased()) {
            let formatted = Self.matchCase(of: plainToken, onto: comp)
            if !containsCandidate(formatted, in: slots, or: secondaryPool) {
                secondaryPool.append(formatted)
            }
        }
        if secondaryPool.count < 3 {
            for comp in checker.completions(for: plainToken).prefix(4)
            where comp.caseInsensitiveCompare(plainToken) != .orderedSame
                && !AutocorrectContextRules.neverAutoSuggest.contains(comp.lowercased()) {
                let formatted = Self.matchCase(of: plainToken, onto: comp)
                if !containsCandidate(formatted, in: slots, or: secondaryPool) {
                    secondaryPool.append(formatted)
                }
            }
        }
        if let autoFix {
            for guess in spatialGuesses(
                for: plainToken,
                previousWord: prevWord,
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

        if emojiSuggestionsEnabled,
           autoFix == nil,
           let emoji = EmojiSuggester.emoji(for: lower) {
            let emojiItem = KeyboardSuggestion(displayText: emoji, replacement: emoji, kind: .emoji)
            if slots.count >= 3 {
                slots[2] = emojiItem
            } else {
                slots.append(emojiItem)
            }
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

        let plainToken = SmartPunctuation.plain(token)
        let plainBefore = SmartPunctuation.plain(beforeInput)
        let lower = plainToken.lowercased()
        if let shortcut = lexiconShortcuts[lower] {
            return shortcut
        }

        guard Self.isWordStandingAlone(plainToken, in: plainBefore) else {
            return nil
        }

        if isTermProtected(plainToken) {
            return nil
        }

        // Preserve camelCase / PascalCase identifiers (`SwiftUI`, `CodeGraff`, `iOS`) and short ALL-CAPS acronyms (`API`, `PR`, `GPU`).
        let isAllCaps = plainToken.count >= 2 && plainToken == plainToken.uppercased() && plainToken != plainToken.lowercased()
        let hasInternalCaps = plainToken.dropFirst().contains(where: \.isUppercase) && !isAllCaps
        if hasInternalCaps {
            return nil
        }

        if let fixed = Self.unambiguousFixes[lower] {
            if isAllCaps && plainToken.count < 3 { return nil }
            let cased = Self.matchCase(of: plainToken, onto: fixed)
            return cased == plainToken ? nil : cased
        }

        if let learned = typingLearning.learnedFix(for: lower) {
            if isAllCaps && plainToken.count < 3 { return nil }
            let cased = Self.matchCase(of: plainToken, onto: learned)
            return cased == plainToken ? nil : cased
        }

        if !isAllCaps,
           plainToken.count >= 2,
           let canonical = AutocorrectContextRules.canonicalSpellings[lower],
           plainToken != canonical {
            return canonical
        }

        if isAllCaps || plainToken.count < 2 {
            return nil
        }

        // Leave valid English words & learned personal words intact.
        if knowsAsValidWord(plainToken) || typingLearning.wordFrequencyCount(lower) >= 3 {
            return nil
        }
        if plainToken.first?.isUppercase == true && !Self.startsSentence(before: plainBefore, token: plainToken) {
            return nil
        }

        let prevWord = Self.previousWord(in: plainBefore, beforeToken: plainToken)
        if let best = spatialGuesses(
            for: plainToken,
            previousWord: prevWord,
            tokenTaps: tokenTaps,
            layout: layout,
            personalOffsets: personalOffsets,
            allowDistance2: false
        ).first {
            let result = Self.matchCase(of: plainToken, onto: best)
            if result != plainToken {
                return result
            }
        }

        if let split = missedSpaceSplit(for: lower, previousWord: prevWord, tokenTaps: tokenTaps, layout: layout) {
            let result = Self.matchCase(of: plainToken, onto: split)
            return result == plainToken ? nil : result
        }

        if let bestDist2 = spatialGuesses(
            for: plainToken,
            previousWord: prevWord,
            tokenTaps: tokenTaps,
            layout: layout,
            personalOffsets: personalOffsets,
            allowDistance2: true
        ).first {
            let result = Self.matchCase(of: plainToken, onto: bestDist2)
            if result != plainToken {
                return result
            }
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
        previousWord: String? = nil,
        tokenTaps: [CGPoint?] = [],
        layout: KeyboardPlaneLayout? = nil,
        personalOffsets: [Character: CGVector] = [:],
        allowDistance2: Bool = true
    ) -> [String] {
        let lower = SmartPunctuation.plain(token).lowercased()
        guard let first = lower.first else { return [] }
        let lowerChars = Array(lower)
        let hasSpatialTaps = layout != nil && tokenTaps.count == lowerChars.count

        var bestByWord: [String: Double] = [:]
        var firstLetters: [Character] = [first]
        for (ch, _) in Self.qwertyCoords where ch != first && Self.areAdjacentKeys(ch, first) {
            firstLetters.append(ch)
        }
        if lowerChars.count >= 2, !firstLetters.contains(lowerChars[1]) {
            firstLetters.append(lowerChars[1])
        }

        func recordCandidate(_ word: String, score: Double?) {
            guard let score else { return }
            if score < (bestByWord[word] ?? .infinity) {
                bestByWord[word] = score
            }
        }

        func scoreCandidate(_ candidate: String, baseEditCost: Double, freqCost: Double) -> Double? {
            guard !AutocorrectContextRules.neverAutoSuggest.contains(candidate.lowercased()) else {
                return nil
            }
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

            var contextBonus = AutocorrectContextRules.bigramBonus(after: previousWord, candidate: candidate)
            if let previousWord {
                let personalBigramCount = typingLearning.bigramCount(after: previousWord, word: candidate)
                if personalBigramCount >= 2 {
                    contextBonus += min(1.4, 0.55 + 0.25 * log(Double(personalBigramCount)))
                }
            }
            let personalWordCount = typingLearning.wordFrequencyCount(candidate)
            let personalWordBonus = personalWordCount >= 3
                ? min(0.65, 0.20 * log(Double(personalWordCount)))
                : 0.0

            return baseEditCost * 2.25 + freqCost * 0.35 + spatialAdjustment - contextBonus - personalWordBonus
        }

        // 1. Repeated-letter collapse (e.g., "helllo" -> "hello", "reallyyy" -> "really").
        for variant in Self.collapseRepeatedLetters(lower) {
            if let entry = lexicon.entry(for: variant.word) {
                recordCandidate(entry.word, score: scoreCandidate(entry.word, baseEditCost: variant.editCost, freqCost: Double(entry.freqCost)))
            } else if checker.isWordValid(variant.word) {
                recordCandidate(variant.word, score: scoreCandidate(variant.word, baseEditCost: variant.editCost, freqCost: 4.5))
            }
        }

        // 2. Single-edit QWERTY spatial & lexicon search + continuous non-adjacent distance scaling.
        let lenCandidates = lexicon.candidates(forLength: lower.count, firstLetters: firstLetters)
        for entry in lenCandidates {
            guard let rawEditCost = Self.singleEditKeyboardCost(from: lower, to: entry.word) else {
                continue
            }
            let refinedCost = Self.refinedSubstitutionCost(baseCost: rawEditCost, source: lowerChars, target: entry.letters)
            recordCandidate(entry.word, score: scoreCandidate(entry.word, baseEditCost: refinedCost, freqCost: Double(entry.freqCost)))
        }

        // 3. Single-edit over triple-repeated key mashing (e.g., "strfff" -> "strff" -> "stuff").
        // Guarded to runs >= 3 so legitimate compound boundaries like "wantto" ("want to") are not truncated.
        let hasTripleRun: Bool = {
            var run = 1
            for idx in 1..<lowerChars.count {
                if lowerChars[idx] == lowerChars[idx - 1] {
                    run += 1
                    if run >= 3 { return true }
                } else {
                    run = 1
                }
            }
            return false
        }()
        if hasTripleRun {
            for variant in Self.collapseRepeatedLetters(lower) {
                let vChars = Array(variant.word)
                guard vChars.count >= 2 else { continue }
                var vFirstLetters: [Character] = [vChars[0]]
                for (ch, _) in Self.qwertyCoords where ch != vChars[0] && Self.areAdjacentKeys(ch, vChars[0]) {
                    vFirstLetters.append(ch)
                }
                for entry in lexicon.candidates(forLength: vChars.count, firstLetters: vFirstLetters) {
                    guard let rawEditCost = Self.singleEditKeyboardCost(from: variant.word, to: entry.word) else {
                        continue
                    }
                    let refined = Self.refinedSubstitutionCost(baseCost: rawEditCost, source: vChars, target: entry.letters) + 0.35
                    recordCandidate(entry.word, score: scoreCandidate(entry.word, baseEditCost: refined, freqCost: Double(entry.freqCost)))
                }
            }
        }

        // 4. Two-adjacent-key substitution pass (handles hand/thumb row-shift slips like "rge" -> "the", "wjem" -> "when").
        if lowerChars.count >= 3 {
            let rankCap = lowerChars.count == 3 ? 4500 : 8000
            for entry in lenCandidates where entry.word.count == lowerChars.count && entry.rank < rankCap {
                guard Self.isTwoAdjacentSubstitution(source: lowerChars, target: entry.letters) else {
                    continue
                }
                recordCandidate(entry.word, score: scoreCandidate(entry.word, baseEditCost: 1.35, freqCost: Double(entry.freqCost)))
            }
        }

        // 5. System spellchecker guesses (distance-1 with QWERTY cost).
        let checkerGuesses = checker.guesses(for: token)
        for guess in checkerGuesses {
            let gLower = SmartPunctuation.plain(guess).lowercased()
            guard !gLower.contains(" "),
                  let rawEditCost = Self.singleEditKeyboardCost(from: lower, to: gLower) else {
                continue
            }
            let refinedCost = Self.refinedSubstitutionCost(baseCost: rawEditCost, source: lowerChars, target: Array(gLower))
            let freqCost = Double(lexicon.entry(for: gLower)?.freqCost ?? 4.8)
            recordCandidate(gLower, score: scoreCandidate(gLower, baseEditCost: refinedCost, freqCost: freqCost))
        }

        // 6. Bounded Damerau-Levenshtein distance-2 recovery across system guesses & high-frequency lexicon.
        if allowDistance2 && bestByWord.isEmpty && lower.count >= 4 {
            for guess in checkerGuesses.prefix(3) {
                let gLower = SmartPunctuation.plain(guess).lowercased()
                guard !gLower.contains(" "),
                      let entry = lexicon.entry(for: gLower),
                      entry.rank < 8000,
                      Self.boundedDamerauLevenshtein(from: lower, to: gLower, maxDistance: 2) != nil else {
                    continue
                }
                recordCandidate(gLower, score: scoreCandidate(gLower, baseEditCost: 2.0, freqCost: Double(entry.freqCost)))
            }

            var dist2FirstLetters = firstLetters
            if lowerChars.count >= 3, !dist2FirstLetters.contains(lowerChars[2]) {
                dist2FirstLetters.append(lowerChars[2])
            }
            for ch in dist2FirstLetters {
                for entry in lexicon.entries(startingWith: ch) where entry.rank < 5500 {
                    guard abs(entry.word.count - lowerChars.count) <= 1,
                          let dist = Self.boundedDamerauLevenshtein(from: lower, to: entry.word, maxDistance: 2),
                          dist <= 2,
                          Self.isKeyboardFriendlyDistance2(source: lowerChars, target: entry, rank: entry.rank),
                          let score = scoreCandidate(entry.word, baseEditCost: 1.95, freqCost: Double(entry.freqCost)),
                          score <= 6.2 else {
                        continue
                    }
                    recordCandidate(entry.word, score: score)
                }
            }
        }

        return bestByWord
            .map { (word: $0.key, cost: $0.value) }
            .sorted {
                if abs($0.cost - $1.cost) > 0.001 { return $0.cost < $1.cost }
                return $0.word < $1.word
            }
            .map(\.word)
    }

    private func missedSpaceSplit(
        for lower: String,
        previousWord: String? = nil,
        tokenTaps: [CGPoint?],
        layout: KeyboardPlaneLayout?
    ) -> String? {
        guard lower.count >= 4, lower.allSatisfy({ $0 >= "a" && $0 <= "z" }) else {
            return nil
        }

        let contractionSplitMap: [String: (display: String, freqCost: Double)] = [
            "i": ("I", 1.8),
            "im": ("I'm", 2.2),
            "ive": ("I've", 2.6),
            "ill": ("I'll", 2.8),
            "id": ("I'd", 2.8),
            "dont": ("don't", 2.2),
            "cant": ("can't", 2.3),
            "wont": ("won't", 2.5),
            "youre": ("you're", 2.6),
            "thats": ("that's", 2.5),
            "whats": ("what's", 2.6),
            "lets": ("let's", 2.6),
            "theyre": ("they're", 2.7),
            "weve": ("we've", 2.8),
            "hes": ("he's", 2.7),
            "shes": ("she's", 2.8),
        ]

        func splitPiece(_ word: String) -> (display: String, lookup: String, freqCost: Double)? {
            guard !AutocorrectContextRules.neverAutoSuggest.contains(word) else { return nil }
            if word == "a" { return ("a", "a", 1.5) }
            if let mapped = contractionSplitMap[word] {
                return (mapped.display, mapped.display.lowercased(), mapped.freqCost)
            }
            guard word.count >= 2, let entry = lexicon.entry(for: word), entry.rank < 4500 else {
                return nil
            }
            return (word, word, Double(entry.freqCost))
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
            var cost = left.freqCost + right.freqCost + 2.8
            if AutocorrectContextRules.isStrongBigram(left.lookup, right.lookup)
                || typingLearning.bigramCount(after: left.lookup, word: right.lookup) >= 2 {
                cost -= 1.6
            }
            if let previousWord,
               AutocorrectContextRules.isStrongBigram(previousWord, left.lookup)
               || typingLearning.bigramCount(after: previousWord, word: left.lookup) >= 2 {
                cost -= 0.6
            }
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
                var cost = left.freqCost + right.freqCost + 2.0
                if AutocorrectContextRules.isStrongBigram(left.lookup, right.lookup)
                    || typingLearning.bigramCount(after: left.lookup, word: right.lookup) >= 2 {
                    cost -= 1.6
                }
                if cost <= 9.2 && (best == nil || cost < best!.cost) {
                    best = ("\(left.display) \(right.display)", cost)
                }
            }
        }

        return best?.text
    }

    private static func refinedSubstitutionCost(baseCost: Double, source: [Character], target: [Character]) -> Double {
        guard source.count == target.count else { return baseCost }
        var diffs: [Int] = []
        for idx in source.indices where source[idx] != target[idx] {
            diffs.append(idx)
            if diffs.count > 1 { return baseCost }
        }
        guard diffs.count == 1 else { return baseCost }
        let idx = diffs[0]
        if areAdjacentKeys(source[idx], target[idx]) { return baseCost }
        let dist = qwertyDistance(source[idx], target[idx])
        return baseCost + max(0.0, min(dist, 5.0) - 1.65) * 0.22
    }

    private static func isTwoAdjacentSubstitution(source: [Character], target: [Character]) -> Bool {
        guard source.count == target.count else { return false }
        var diffs: [Int] = []
        for idx in source.indices where source[idx] != target[idx] {
            diffs.append(idx)
            if diffs.count > 2 { return false }
        }
        guard diffs.count == 2 else { return false }
        return areAdjacentKeys(source[diffs[0]], target[diffs[0]])
            && areAdjacentKeys(source[diffs[1]], target[diffs[1]])
    }

    private static func isKeyboardFriendlyDistance2(source: [Character], target: SwipeLexicon.Entry, rank: Int) -> Bool {
        if rank < 2500 { return true }
        let sharedLetters = Set(source).intersection(target.letterSet).count
        return sharedLetters >= max(2, source.count - 2)
    }

    nonisolated static func collapseRepeatedLetters(_ word: String) -> [(word: String, editCost: Double)] {
        guard word.count >= 3,
              !AutocorrectContextRules.expressiveAllowlist.contains(word) else {
            return []
        }
        let chars = Array(word)
        var hasRun = false
        for idx in 1..<chars.count where chars[idx] == chars[idx - 1] {
            hasRun = true
            break
        }
        guard hasRun else { return [] }

        var clamp3To2: [Character] = []
        var clamp3To1: [Character] = []
        var clampAllTo1: [Character] = []
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            var j = i + 1
            while j < chars.count && chars[j] == ch {
                j += 1
            }
            let runLen = j - i
            for _ in 0..<min(runLen, 2) {
                clamp3To2.append(ch)
            }
            if runLen >= 3 {
                clamp3To1.append(ch)
            } else {
                for _ in 0..<runLen { clamp3To1.append(ch) }
            }
            clampAllTo1.append(ch)
            i = j
        }

        var out: [(word: String, editCost: Double)] = []
        var seen: Set<String> = [word]
        let s2 = String(clamp3To2)
        if seen.insert(s2).inserted {
            out.append((s2, 0.50))
        }
        let s31 = String(clamp3To1)
        if seen.insert(s31).inserted {
            out.append((s31, 0.55))
        }
        let s1 = String(clampAllTo1)
        if seen.insert(s1).inserted {
            out.append((s1, 0.85))
        }
        return out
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
        let plainBefore = SmartPunctuation.plain(before)
        let trimmed = plainBefore.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawList: [String]
        if trimmed.isEmpty || trimmed.hasSuffix(".") || trimmed.hasSuffix("!") || trimmed.hasSuffix("?") || plainBefore.hasSuffix("\n") {
            rawList = ["I", "The", "Thanks"]
        } else if let prev = Self.previousCompletedWord(in: plainBefore) {
            var merged: [String] = typingLearning.nextWords(after: prev, limit: 3)
            for fallback in AutocorrectContextRules.contextualBigrams[prev] ?? ["the", "to", "and"]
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
        let plain = SmartPunctuation.plain(before)
        guard plain.last?.isWhitespace == true else { return nil }
        let stripped = plain.trimmingCharacters(in: .whitespaces)
        guard !stripped.isEmpty else { return nil }
        return currentToken(in: stripped)?.lowercased()
    }

    static func previousWord(in before: String, beforeToken token: String) -> String? {
        let plainBefore = SmartPunctuation.plain(before)
        let plainToken = SmartPunctuation.plain(token)
        guard plainBefore.hasSuffix(plainToken) else { return nil }
        let prefix = String(plainBefore.dropLast(plainToken.count))
        return previousCompletedWord(in: prefix)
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
            for j in 1...m {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                var val = min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
                if i > 1, j > 1, s[i - 1] == t[j - 2], s[i - 2] == t[j - 1] {
                    val = min(val, dp[i - 2][j - 2] + 1)
                }
                dp[i][j] = val
            }
        }
        return dp[n][m] <= maxDistance ? dp[n][m] : nil
    }

    nonisolated static func qwertyDistance(_ a: Character, _ b: Character) -> Double {
        guard let pa = qwertyCoords[a], let pb = qwertyCoords[b] else { return 6.0 }
        return hypot(pa.x - pb.x, pa.y - pb.y)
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
        "dontt": "don't",
        "cant": "can't",
        "cantt": "can't",
        "wont": "won't",
        "wontt": "won't",
        "didnt": "didn't",
        "didint": "didn't",
        "doesnt": "doesn't",
        "doesint": "doesn't",
        "isnt": "isn't",
        "isntt": "isn't",
        "arent": "aren't",
        "wasnt": "wasn't",
        "wasntt": "wasn't",
        "werent": "weren't",
        "hasnt": "hasn't",
        "havent": "haven't",
        "haventt": "haven't",
        "hadnt": "hadn't",
        "wouldnt": "wouldn't",
        "woudlnt": "wouldn't",
        "couldnt": "couldn't",
        "coudlnt": "couldn't",
        "shouldnt": "shouldn't",
        "shoudlnt": "shouldn't",
        "hes": "he's",
        "shes": "she's",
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
        "thast": "that's",
        "whats": "what's",
        "wahts": "what's",
        "whos": "who's",
        "theres": "there's",
        "heres": "here's",
        "lets": "let's",
        "aint": "ain't",
        "shouldve": "should've",
        "wouldve": "would've",
        "couldve": "could've",
        "mightve": "might've",
        "mustve": "must've",
        "yall": "y'all",
        "teh": "the",
        "hte": "the",
        "adn": "and",
        "nad": "and",
        "amd": "and",
        "taht": "that",
        "tht": "that",
        "tjat": "that",
        "tjis": "this",
        "tjere": "there",
        "thier": "their",
        "recieve": "receive",
        "beleive": "believe",
        "seperate": "separate",
        "definately": "definitely",
        "definitly": "definitely",
        "defintely": "definitely",
        "occured": "occurred",
        "untill": "until",
        "wierd": "weird",
        "becuase": "because",
        "becasue": "because",
        "becouse": "because",
        "becuse": "because",
        "beacuse": "because",
        "jsut": "just",
        "knwo": "know",
        "knpw": "know",
        "waht": "what",
        "whjat": "what",
        "wjat": "what",
        "wjem": "when",
        "wiht": "with",
        "woth": "with",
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
        "yiu": "you",
        "fo": "of",
        "ot": "to",
        "fro": "for",
        "fom": "from",
        "whihc": "which",
        "peopel": "people",
        "pepole": "people",
        "realy": "really",
        "alot": "a lot",
        "probly": "probably",
        "probaly": "probably",
        "probalby": "probably",
        "tommorow": "tomorrow",
        "tomorow": "tomorrow",
        "tomrrow": "tomorrow",
        "langauge": "language",
        "keybaord": "keyboard",
        "keybord": "keyboard",
        "somethign": "something",
        "somethng": "something",
        "somthing": "something",
        "everythign": "everything",
        "evrything": "everything",
        "anythign": "anything",
        "anythng": "anything",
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
        "actualy": "actually",
        "basicaly": "basically",
        "literaly": "literally",
        "normaly": "normally",
        "usualy": "usually",
        "finaly": "finally",
        "generaly": "generally",
        "especialy": "especially",
        "immediatly": "immediately",
        "seperately": "separately",
        "thikn": "think",
        "snese": "sense",
        "agian": "again",
        "fastrer": "faster",
        "thnaks": "thanks",
        "thnks": "thanks",
        "godo": "good",
        "goimg": "going",
        "thimg": "thing",
        "moring": "morning",
        "coure": "course",
        "minuts": "minutes",
        "messge": "message",
        "intersting": "interesting",
        "importnt": "important",
        "awesme": "awesome",
        "reelase": "release",
        "beter": "better",
        "alredy": "already",
        "origional": "original",
        "exaclty": "exactly",
        "exacly": "exactly",
        "freind": "friend",
        "freinds": "friends",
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
    ]

    nonisolated static func fallbackBigrams(after word: String) -> [String] {
        AutocorrectContextRules.contextualBigrams[SmartPunctuation.plain(word).lowercased()] ?? []
    }
}
