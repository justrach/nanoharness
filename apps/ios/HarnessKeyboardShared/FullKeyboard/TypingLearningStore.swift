import Foundation

nonisolated struct TypingLearningRecord: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case retyped
        case picked
        case undone
        case keptTyped
    }

    var kind: Kind
    var typed: String
    var final: String
    var at: TimeInterval
}

nonisolated struct LearnedFixInsight: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(typed)->\(final)" }
    let typed: String
    let final: String
    let count: Int
}

nonisolated struct LearnedBigramInsight: Codable, Equatable, Identifiable, Sendable {
    var id: String { pair }
    let pair: String
    let count: Int
}

nonisolated struct TypingLearningSnapshot: Codable, Equatable, Sendable {
    static let maxRecords = 1_000
    static let maxWords = 1_500
    static let maxBigrams = 250
    static let maxFollowersPerBigram = 6

    var generation: TimeInterval = 0
    var records: [TypingLearningRecord] = []
    var wordCounts: [String: Int] = [:]
    var bigrams: [String: [String: Int]] = [:]
}

nonisolated enum TypingSlipRules {
    static let minimumRepeatCount = 2

    /// Returns `true` when `typed` is plausibly a slip of `final` (weighted QWERTY edit distance
    /// <= max(1, final.count / 4) with matching or adjacent starting letters), rejecting unrelated
    /// changes of mind or simple word completions.
    static func isSlip(typed: String, final: String) -> Bool {
        func plain(_ word: String) -> [Character] {
            Array(word.lowercased().filter { $0 != "'" && $0 != "’" })
        }
        let a = plain(typed)
        let b = plain(final)
        if a == b { return true }
        guard a.count >= 2, b.count >= 2,
              a.allSatisfy(\.isLetter), b.allSatisfy(\.isLetter) else {
            return false
        }
        func near(_ x: Character, _ y: Character) -> Bool {
            x == y || AutocorrectEngine.areAdjacentKeys(x, y)
        }
        guard near(a[0], b[0]) || a[0] == b[1] || a[1] == b[0] else {
            return false
        }
        return slipCost(a, b, near: near) <= max(1.0, Double(b.count) / 4.0)
    }

    private static func slipCost(_ a: [Character], _ b: [Character], near: (Character, Character) -> Bool) -> Double {
        func step(_ s: [Character], _ i: Int) -> Double {
            i > 0 && s[i] == s[i - 1] ? 0.5 : 1.0
        }
        var d = Array(repeating: Array(repeating: 0.0, count: b.count + 1), count: a.count + 1)
        for i in 1...a.count { d[i][0] = d[i - 1][0] + step(a, i - 1) }
        for j in 1...b.count { d[0][j] = d[0][j - 1] + step(b, j - 1) }
        for i in 1...a.count {
            for j in 1...b.count {
                let sub = a[i - 1] == b[j - 1] ? 0.0 : (near(a[i - 1], b[j - 1]) ? 0.5 : 1.0)
                var cost = min(d[i - 1][j - 1] + sub, d[i - 1][j] + step(a, i - 1), d[i][j - 1] + step(b, j - 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    cost = min(cost, d[i - 2][j - 2] + 0.5)
                }
                d[i][j] = cost
            }
        }
        return d[a.count][b.count]
    }

    static func deriveFixes(from records: [TypingLearningRecord], rejected: Set<String>) -> [String: String] {
        var fixes: [String: [String: (spelling: String, count: Int)]] = [:]
        var extraRejected = rejected

        for record in records where record.kind == .undone || record.kind == .keptTyped {
            extraRejected.insert(record.final.lowercased())
        }

        for record in records where record.kind == .retyped || record.kind == .picked {
            let typo = record.typed.lowercased()
            let word = record.final.lowercased()
            guard typo.count >= 2,
                  isWord(typo), isWord(word),
                  typo != word,
                  !word.hasPrefix(typo) else {
                continue
            }
            if record.kind == .retyped && !isSlip(typed: typo, final: word) {
                continue
            }
            var entry = fixes[typo, default: [:]][word] ?? (spelling: record.final, count: 0)
            entry.count += 1
            if record.final == word {
                entry.spelling = word
            }
            fixes[typo, default: [:]][word] = entry
        }

        var derived: [String: String] = [:]
        for (typo, targets) in fixes where targets.count == 1 && !extraRejected.contains(typo) {
            guard let only = targets.first,
                  only.value.count >= minimumRepeatCount,
                  fixes[only.key]?[typo] == nil else {
                continue
            }
            derived[typo] = only.value.spelling
        }
        return derived
    }

    private static func isWord(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isLetter || $0 == "'" || $0 == "’" }
    }
}

/// On-device store learning recurring personal typo fixes, frequent personal vocabulary,
/// and next-word bigrams while respecting rejections and Privacy resets.
final class TypingLearningStore: @unchecked Sendable {
    static let shared = TypingLearningStore()

    private let lock = NSLock()
    private let storageURL: URL?
    private let resetAtProvider: () -> TimeInterval
    private let summaryReporter: ((Int, Int, Int) -> Void)?
    private var snapshot = TypingLearningSnapshot()
    private var derivedFixes: [String: String] = [:]
    private var dirty = false

    init(
        storageURL: URL? = KeyboardAppGroup.typingLearningFileURL,
        resetAtProvider: @escaping () -> TimeInterval = { KeyboardBridge.shared.typingLearningResetAt },
        summaryReporter: ((Int, Int, Int) -> Void)? = { fixes, words, bigrams in
            KeyboardBridge.shared.typingLearningSummary = (fixes, words, bigrams)
        }
    ) {
        self.storageURL = storageURL
        self.resetAtProvider = resetAtProvider
        self.summaryReporter = summaryReporter
        load()
    }

    func recordCorrection(
        kind: TypingLearningRecord.Kind,
        typed: String,
        final: String,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        let cleanTyped = SmartPunctuation.plain(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        let cleanFinal = SmartPunctuation.plain(final.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleanTyped.isEmpty, !cleanFinal.isEmpty else { return }

        lock.lock()
        applyResetLockedIfNeeded()
        snapshot.records.append(TypingLearningRecord(kind: kind, typed: cleanTyped, final: cleanFinal, at: now))
        if snapshot.records.count > TypingLearningSnapshot.maxRecords {
            snapshot.records.removeFirst(snapshot.records.count - TypingLearningSnapshot.maxRecords)
        }
        rebuildDerivedLocked()
        dirty = true
        let counts = summaryCountsLocked()
        lock.unlock()

        summaryReporter?(counts.fixes, counts.words, counts.bigrams)
    }

    func recordCommittedWord(_ word: String, previousWord: String?) {
        let cleaned = SmartPunctuation.plain(word.trimmingCharacters(in: .whitespacesAndNewlines))
        guard cleaned.count >= 2,
              cleaned.allSatisfy({ $0.isLetter || $0 == "'" }) else {
            return
        }
        let prev = previousWord.map {
            SmartPunctuation.plain($0.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
        }

        lock.lock()
        applyResetLockedIfNeeded()
        snapshot.wordCounts[cleaned, default: 0] += 1
        if snapshot.wordCounts.count > TypingLearningSnapshot.maxWords {
            let trimmed = snapshot.wordCounts
                .sorted { $0.value > $1.value }
                .prefix(TypingLearningSnapshot.maxWords)
            snapshot.wordCounts = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }

        if let prev, prev.count >= 1,
           prev.allSatisfy({ $0.isLetter || $0 == "'" }) {
            var followers = snapshot.bigrams[prev] ?? [:]
            followers[cleaned, default: 0] += 1
            if followers.count > TypingLearningSnapshot.maxFollowersPerBigram {
                let kept = followers
                    .sorted { $0.value > $1.value }
                    .prefix(TypingLearningSnapshot.maxFollowersPerBigram)
                followers = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
            }
            snapshot.bigrams[prev] = followers
            if snapshot.bigrams.count > TypingLearningSnapshot.maxBigrams {
                let keptPrefixes = snapshot.bigrams
                    .mapValues { $0.values.reduce(0, +) }
                    .sorted { $0.value > $1.value }
                    .prefix(TypingLearningSnapshot.maxBigrams)
                    .map(\.key)
                let allowed = Set(keptPrefixes)
                snapshot.bigrams = snapshot.bigrams.filter { allowed.contains($0.key) }
            }
        }
        dirty = true
        lock.unlock()
    }

    func learnedFix(for lowercasedToken: String, rejected: Set<String> = []) -> String? {
        let key = lowercasedToken.lowercased()
        guard !rejected.contains(key) else { return nil }
        lock.lock()
        applyResetLockedIfNeeded()
        let fix = derivedFixes[key]
        lock.unlock()
        return fix
    }

    func nextWords(after lowercasedPrev: String, limit: Int = 3) -> [String] {
        let key = lowercasedPrev.lowercased()
        lock.lock()
        applyResetLockedIfNeeded()
        let followers = snapshot.bigrams[key] ?? [:]
        lock.unlock()

        return followers
            .filter { $0.value >= 2 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit)
            .map(\.key)
    }

    func frequentPersonalWords(matching prefix: String, limit: Int = 3) -> [String] {
        let lower = prefix.lowercased()
        guard lower.count >= 2 else { return [] }
        lock.lock()
        applyResetLockedIfNeeded()
        let candidates = snapshot.wordCounts.filter {
            $0.value >= 3 && $0.key.lowercased().hasPrefix(lower) && $0.key.lowercased() != lower
        }
        lock.unlock()

        return candidates
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit)
            .map(\.key)
    }

    func topPersonalWords(minCount: Int = 2, limit: Int = 200) -> [String] {
        lock.lock()
        applyResetLockedIfNeeded()
        let candidates = snapshot.wordCounts.filter { $0.value >= minCount }
        lock.unlock()

        return candidates
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit)
            .map { $0.key.lowercased() }
    }

    func bigramCount(after lowercasedPrev: String, word: String) -> Int {
        let prevKey = SmartPunctuation.plain(lowercasedPrev).lowercased()
        let targetWord = SmartPunctuation.plain(word).lowercased()
        lock.lock()
        applyResetLockedIfNeeded()
        let followers = snapshot.bigrams[prevKey] ?? [:]
        lock.unlock()

        var total = 0
        for (follower, count) in followers where SmartPunctuation.plain(follower).lowercased() == targetWord {
            total += count
        }
        return total
    }

    func wordFrequencyCount(_ word: String) -> Int {
        let targetWord = SmartPunctuation.plain(word).lowercased()
        lock.lock()
        applyResetLockedIfNeeded()
        var total = 0
        for (key, count) in snapshot.wordCounts where SmartPunctuation.plain(key).lowercased() == targetWord {
            total += count
        }
        lock.unlock()
        return total
    }

    func apostropheLean(from typed: String, to candidate: String) -> Double {
        func plainLetters(_ text: String) -> String {
            SmartPunctuation.plain(text).lowercased().filter { $0 != "'" }
        }
        let plainTyped = SmartPunctuation.plain(typed).lowercased()
        let plainCandidate = SmartPunctuation.plain(candidate).lowercased()
        guard plainTyped != plainCandidate,
              plainLetters(plainTyped) == plainLetters(plainCandidate) else {
            return 0
        }

        lock.lock()
        applyResetLockedIfNeeded()
        let records = snapshot.records
        lock.unlock()

        var score = 0.0
        for record in records {
            let rTyped = SmartPunctuation.plain(record.typed).lowercased()
            let rFinal = SmartPunctuation.plain(record.final).lowercased()
            switch record.kind {
            case .picked, .retyped:
                if rTyped == plainTyped && rFinal == plainCandidate {
                    score += 0.75
                } else if rTyped == plainCandidate && rFinal == plainTyped {
                    score -= 0.75
                }
            case .undone:
                if rTyped == plainCandidate && rFinal == plainTyped {
                    score -= 1.0
                } else if rTyped == plainTyped && rFinal == plainCandidate {
                    score += 0.75
                }
            case .keptTyped:
                if rTyped == plainTyped || rFinal == plainTyped {
                    score -= 1.0
                }
            }
        }
        return min(2.0, max(-2.0, score))
    }

    func summaryCounts() -> (fixes: Int, words: Int, bigrams: Int) {
        lock.lock()
        applyResetLockedIfNeeded()
        let counts = summaryCountsLocked()
        lock.unlock()
        return counts
    }

    func topTypingFixes(limit: Int = 20) -> [LearnedFixInsight] {
        lock.lock()
        applyResetLockedIfNeeded()
        struct Pair: Hashable {
            let typed: String
            let final: String
        }
        var counts: [Pair: Int] = [:]
        for record in snapshot.records where record.kind == .retyped || record.kind == .picked {
            let typed = record.typed.lowercased()
            let final = record.final.lowercased()
            guard typed.count >= 2,
                  typed != final,
                  !final.hasPrefix(typed) else {
                continue
            }
            if record.kind == .retyped && !TypingSlipRules.isSlip(typed: typed, final: final) {
                continue
            }
            counts[Pair(typed: typed, final: final), default: 0] += 1
        }
        lock.unlock()

        return counts
            .map { LearnedFixInsight(typed: $0.key.typed, final: $0.key.final, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.typed < $1.typed : $0.count > $1.count }
            .prefix(limit)
            .map { $0 }
    }

    func removeTypingFix(typed: String, final: String) {
        let lowerTyped = typed.lowercased()
        let lowerFinal = final.lowercased()
        lock.lock()
        applyResetLockedIfNeeded()
        let beforeCount = snapshot.records.count
        snapshot.records.removeAll {
            ($0.kind == .retyped || $0.kind == .picked)
                && $0.typed.lowercased() == lowerTyped
                && $0.final.lowercased() == lowerFinal
        }
        if snapshot.records.count != beforeCount {
            rebuildDerivedLocked()
            dirty = true
        }
        let counts = summaryCountsLocked()
        lock.unlock()
        summaryReporter?(counts.fixes, counts.words, counts.bigrams)
        flush()
    }

    func topBigrams(limit: Int = 12) -> [LearnedBigramInsight] {
        lock.lock()
        applyResetLockedIfNeeded()
        var list: [LearnedBigramInsight] = []
        for (prev, followers) in snapshot.bigrams {
            for (next, count) in followers where count >= 2 {
                list.append(LearnedBigramInsight(pair: "\(prev) \(next)", count: count))
            }
        }
        lock.unlock()

        return list
            .sorted { $0.count == $1.count ? $0.pair < $1.pair : $0.count > $1.count }
            .prefix(limit)
            .map { $0 }
    }

    func reloadFromDisk() {
        load()
    }

    func flush() {
        lock.lock()
        applyResetLockedIfNeeded()
        guard dirty else {
            lock.unlock()
            return
        }
        let copy = snapshot
        let counts = summaryCountsLocked()
        dirty = false
        lock.unlock()

        summaryReporter?(counts.fixes, counts.words, counts.bigrams)
        guard let storageURL,
              let data = try? JSONEncoder().encode(copy) else {
            return
        }
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var dirURL = dir
        try? dirURL.setResourceValues(excluded)
        if (try? data.write(to: storageURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil {
            var fileURL = storageURL
            try? fileURL.setResourceValues(excluded)
        }
    }

    func applyResetIfNeeded() {
        lock.lock()
        applyResetLockedIfNeeded()
        lock.unlock()
    }

    func reset(now: TimeInterval = Date().timeIntervalSince1970) {
        lock.lock()
        snapshot = TypingLearningSnapshot(generation: now)
        derivedFixes.removeAll()
        dirty = false
        lock.unlock()

        if let storageURL {
            try? FileManager.default.removeItem(at: storageURL)
        }
        summaryReporter?(0, 0, 0)
    }

    private func load() {
        let resetAt = resetAtProvider()
        var loaded = TypingLearningSnapshot(generation: resetAt)
        if let storageURL,
           let data = try? Data(contentsOf: storageURL),
           let decoded = try? JSONDecoder().decode(TypingLearningSnapshot.self, from: data),
           decoded.generation >= resetAt {
            loaded = decoded
        } else if let storageURL {
            try? FileManager.default.removeItem(at: storageURL)
        }
        lock.lock()
        snapshot = loaded
        rebuildDerivedLocked()
        lock.unlock()
    }

    private func applyResetLockedIfNeeded() {
        let resetAt = resetAtProvider()
        guard resetAt > snapshot.generation else { return }
        snapshot = TypingLearningSnapshot(generation: resetAt)
        derivedFixes.removeAll()
        dirty = false
        if let storageURL {
            try? FileManager.default.removeItem(at: storageURL)
        }
    }

    private func rebuildDerivedLocked() {
        derivedFixes = TypingSlipRules.deriveFixes(from: snapshot.records, rejected: [])
    }

    private func summaryCountsLocked() -> (fixes: Int, words: Int, bigrams: Int) {
        (derivedFixes.count, snapshot.wordCounts.count, snapshot.bigrams.count)
    }
}
