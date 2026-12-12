import CoreGraphics
import Foundation

/// Retroactive word `t-1` context repair: snapshots spatially plausible and transposition
/// runner-up candidates when word `t-1` commits on Space, evaluates contextual and bigram evidence
/// once word `t` commits, enforces strict proxy safety checks before editing, and tracks
/// 1-tap undo/reapply state and session suppression.
nonisolated enum RetroactiveWordRepair {
    struct Candidate: Equatable, Sendable {
        enum Kind: UInt8, Equatable, Sendable {
            case substitution
            case transposition
        }

        let word: String
        let deltaTouch: Double
        let kind: Kind
    }

    struct FinishedWord: Equatable, Sendable {
        let text: String
        let typed: String
        let before: String
        let rawBefore: String
        let rawWord: String
        let previous: String?
        let startsSentence: Bool
        let after: String?
        let selectionEpoch: UInt64
        let at: TimeInterval
        let candidates: [Candidate]
    }

    struct UndoUnit: Equatable, Sendable {
        let wrong: String
        let right: String
        let next: String
        let restoredPlain: String
        let correctedPlain: String
        let ending: String
        let renderedCorrectedFull: String
        let renderedRestoredFull: String
        let prefixPlain: String
        let expectedBefore: String
        let restoredExpectedBefore: String
        let after: String?
    }

    struct SuppressedPair: Equatable, Sendable {
        let wrong: String
        let right: String
    }

    struct State: Sendable {
        static let maxSuppressed = 16
        static let maxAgeSeconds: TimeInterval = 5.0
        static let maxSpanUTF16 = 24
        static let maxCandidates = 6

        var selectionEpoch: UInt64 = 0
        var liveUndo: UndoUnit?
        var reapplyUnit: UndoUnit?
        private(set) var suppressed: [SuppressedPair] = []

        mutating func clearTransient() {
            liveUndo = nil
            reapplyUnit = nil
        }

        mutating func resetForField() {
            clearTransient()
            selectionEpoch &+= 1
        }

        mutating func cursorMoved() {
            clearTransient()
            selectionEpoch &+= 1
        }

        mutating func suppress(wrong: String, right: String) {
            let pair = SuppressedPair(wrong: wrong.lowercased(), right: right.lowercased())
            suppressed.removeAll { $0 == pair }
            suppressed.append(pair)
            while suppressed.count > Self.maxSuppressed {
                suppressed.removeFirst()
            }
        }

        mutating func unsuppress(wrong: String, right: String) {
            let pair = SuppressedPair(wrong: wrong.lowercased(), right: right.lowercased())
            suppressed.removeAll { $0 == pair }
        }

        func isSuppressed(wrong: String, right: String? = nil) -> Bool {
            let w = wrong.lowercased()
            guard let right else {
                return suppressed.contains { $0.wrong == w }
            }
            let r = right.lowercased()
            return suppressed.contains { $0.wrong == w && $0.right == r }
        }
    }

    static let commonTLDs: Set<String> = [
        "com", "org", "net", "edu", "gov", "io", "co", "ai", "app", "dev", "ly", "me", "xyz",
    ]

    static func sharedASCIIPrefixLength(_ first: String, _ second: String, limit: Int) -> Int {
        guard limit > 0 else { return 0 }
        var count = 0
        var i1 = first.startIndex
        var i2 = second.startIndex
        while count < limit, i1 < first.endIndex, i2 < second.endIndex {
            let c1 = first[i1]
            let c2 = second[i2]
            guard c1 == c2, c1.isASCII, c1.isLetter else { break }
            count += 1
            i1 = first.index(after: i1)
            i2 = second.index(after: i2)
        }
        return count
    }

    /// Captures up to `State.maxCandidates` runner-up alternatives (key-border adjacent substitutions
    /// and adjacent-letter transpositions) strictly from the typed word and its tap sequence.
    static func snapshotCandidates(
        typed: String,
        taps: [CGPoint?],
        layout: KeyboardPlaneLayout?,
        personalOffsets: [Character: CGVector],
        lexicon: SwipeLexicon = .shared
    ) -> [Candidate] {
        let lower = SmartPunctuation.plain(typed).lowercased()
        let chars = Array(lower)
        let n = chars.count
        guard n >= 2,
              !lower.contains("'"),
              chars.allSatisfy({ $0 >= "a" && $0 <= "z" }),
              let typedEntry = lexicon.entry(for: lower) else {
            return []
        }

        var firstLetters: [Character] = [chars[0]]
        for ch in "abcdefghijklmnopqrstuvwxyz" where ch != chars[0] && AutocorrectEngine.areAdjacentKeys(ch, chars[0]) {
            firstLetters.append(ch)
        }
        if !firstLetters.contains(chars[1]) {
            firstLetters.append(chars[1])
        }

        var bestByWord: [String: (delta: Double, kind: Candidate.Kind)] = [:]
        let candidates = lexicon.candidates(forLength: n, firstLetters: firstLetters)

        // 1. Key-border adjacent substitutions with strong word-frequency advantage.
        if let layout, taps.count == n {
            for entry in candidates where entry.word != lower && entry.word.count == n {
                guard !AutocorrectContextRules.neverAutoSuggest.contains(entry.word),
                      Double(entry.freqCost) + 1.0 < Double(typedEntry.freqCost) else {
                    continue
                }
                let candChars = entry.letters
                guard candChars.count == n else { continue }
                var diffIndices: [Int] = []
                for idx in 0..<n where chars[idx] != candChars[idx] {
                    diffIndices.append(idx)
                    if diffIndices.count > 1 { break }
                }
                guard diffIndices.count == 1 else { continue }
                let diffIdx = diffIndices[0]
                guard AutocorrectEngine.areAdjacentKeys(chars[diffIdx], candChars[diffIdx]),
                      let tap = taps[diffIdx],
                      let candTap = DynamicKeyTargeting.spatialTapCost(
                        tap: tap,
                        letter: candChars[diffIdx],
                        layout: layout,
                        personalOffsets: personalOffsets
                      ),
                      let typedTap = DynamicKeyTargeting.spatialTapCost(
                        tap: tap,
                        letter: chars[diffIdx],
                        layout: layout,
                        personalOffsets: personalOffsets
                      ) else {
                    continue
                }
                let delta = candTap - typedTap
                guard delta <= 1.25 else { continue }
                if delta < (bestByWord[entry.word]?.delta ?? .infinity) {
                    bestByWord[entry.word] = (delta, .substitution)
                }
            }
        }

        // 2. Adjacent-letter transpositions on 4+ letter words (e.g., form <-> from).
        if n >= 4 {
            for entry in candidates where entry.word != lower && entry.word.count == n {
                guard !AutocorrectContextRules.neverAutoSuggest.contains(entry.word) else { continue }
                let candChars = entry.letters
                guard candChars.count == n else { continue }
                var diffs: [Int] = []
                for idx in 0..<n where chars[idx] != candChars[idx] {
                    diffs.append(idx)
                    if diffs.count > 2 { break }
                }
                guard diffs.count == 2,
                      diffs[1] == diffs[0] + 1,
                      chars[diffs[0]] == candChars[diffs[1]],
                      chars[diffs[1]] == candChars[diffs[0]] else {
                    continue
                }
                let delta = 1.0
                if delta < (bestByWord[entry.word]?.delta ?? .infinity) {
                    bestByWord[entry.word] = (delta, .transposition)
                }
            }
        }

        return bestByWord
            .map { Candidate(word: $0.key, deltaTouch: $0.value.delta, kind: $0.value.kind) }
            .sorted {
                if abs($0.deltaTouch - $1.deltaTouch) > 0.001 {
                    return $0.deltaTouch < $1.deltaTouch
                }
                return $0.word < $1.word
            }
            .prefix(State.maxCandidates)
            .map { $0 }
    }

    /// Selects the lowest-cost spatially or transposition-captured candidate when word `t`
    /// (`next`) forms a strong bigram with the candidate and not with the literal word.
    static func chooseSpatialCandidate(
        from candidates: [Candidate],
        literal: String,
        previous: String?,
        next: String,
        typingLearning: TypingLearningStore
    ) -> String? {
        guard !candidates.isEmpty else { return nil }
        let litLower = SmartPunctuation.plain(literal).lowercased()
        let nextLower = SmartPunctuation.plain(next).lowercased()
        guard !nextLower.isEmpty else { return nil }

        func hasBigram(_ first: String, _ second: String) -> Bool {
            AutocorrectContextRules.isStrongBigram(first, second)
                || typingLearning.bigramCount(after: first, word: second) >= 2
        }

        guard !hasBigram(litLower, nextLower) else { return nil }
        let prevStrongWithLit = previous.map { hasBigram($0, litLower) } ?? false

        for cand in candidates {
            guard !AutocorrectContextRules.neverAutoSuggest.contains(cand.word),
                  hasBigram(cand.word, nextLower) else {
                continue
            }
            if let previous, prevStrongWithLit, !hasBigram(previous, cand.word) {
                continue
            }
            return cand.word
        }
        return nil
    }

    /// Runs the 7-point pre-flight safety check before rewriting span `w_{t-1} + " " + w_t`
    /// inside the host text field.
    static func canRewrite(
        finished: FinishedWord,
        plainToken: String,
        ending: String,
        rawBefore: String,
        after: String?,
        selectedText: String?,
        isProseField: Bool,
        currentEpoch: UInt64,
        now: TimeInterval,
        isProtected: Bool
    ) -> (oldRawSpan: String, charBeforeSpan: Character?)? {
        // 1. Strict prose field, valid ending delimiter, and domain-TLD guard.
        guard isProseField,
              ending == " " || (ending.count == 1 && SmartPunctuation.clauseClosing.contains(ending.first!)) else {
            return nil
        }
        if ending == ".", commonTLDs.contains(plainToken.lowercased()) {
            return nil
        }

        // 2. Zero active selection & unchanged right context.
        guard (selectedText ?? "").isEmpty, after == finished.after else {
            return nil
        }

        // 3. No cursor jumps & within the staleness window.
        let elapsed = now - finished.at
        guard currentEpoch == finished.selectionEpoch,
              elapsed >= 0,
              elapsed <= State.maxAgeSeconds else {
            return nil
        }

        // 4. Explicit-intent / vocabulary / suppression protection.
        guard !isProtected, !plainToken.isEmpty else {
            return nil
        }

        // 5. Plain-normalized prefix alignment with the host text before cursor.
        guard rawBefore.count >= plainToken.count else { return nil }
        let rawToken = String(rawBefore.suffix(plainToken.count))
        guard SmartPunctuation.plain(rawToken) == plainToken else { return nil }
        let plainBefore = SmartPunctuation.plain(rawBefore)
        if finished.before.count <= 64 {
            guard plainBefore == finished.before + plainToken else { return nil }
        } else {
            guard plainBefore.hasSuffix(String(finished.before.suffix(64)) + plainToken) else { return nil }
        }

        // 6. Exact BMP-safe UTF-8 & UTF-16 span checks and zero external drift preceding `w_{t-1}`.
        let oldRawSpan = finished.rawWord + " " + rawToken
        guard oldRawSpan.count == oldRawSpan.utf16.count,
              oldRawSpan.utf16.count <= State.maxSpanUTF16,
              !oldRawSpan.unicodeScalars.contains(where: {
                  $0.value > 0xFFFF || $0.value == 0xFFFC || $0.properties.isEmojiPresentation
                      || $0.properties.canonicalCombiningClass != .notReordered
              }),
              rawBefore.utf8.count >= oldRawSpan.utf8.count,
              rawBefore.utf8.suffix(oldRawSpan.utf8.count).elementsEqual(oldRawSpan.utf8),
              rawBefore.utf16.count >= oldRawSpan.utf16.count,
              rawBefore.utf16.suffix(oldRawSpan.utf16.count).elementsEqual(oldRawSpan.utf16) else {
            return nil
        }

        if finished.rawBefore.utf16.count <= 64 {
            let expectedFull = finished.rawBefore + rawToken
            guard rawBefore.utf16.elementsEqual(expectedFull.utf16) else { return nil }
        } else {
            let windowTail = String(finished.rawBefore.suffix(64)) + rawToken
            guard rawBefore.utf16.count >= windowTail.utf16.count,
                  rawBefore.utf16.suffix(windowTail.utf16.count).elementsEqual(windowTail.utf16) else {
                return nil
            }
        }

        // 7. Clean left boundary before `w_{t-1}` (guards @mentions, #tags, /paths, inline code, attachments).
        let prefixBeforeSpan = rawBefore.dropLast(oldRawSpan.count)
        let charBeforeSpan = prefixBeforeSpan.last
        if let prevChar = charBeforeSpan {
            guard prevChar == " " || prevChar == "\n" || "([{\"'“‘".contains(prevChar) else {
                return nil
            }
        }
        if prefixBeforeSpan.suffix(4).contains("\u{FFFC}") { return nil }
        if SmartPunctuation.isInsideInlineCode(String(prefixBeforeSpan)) { return nil }

        return (oldRawSpan, charBeforeSpan)
    }
}
