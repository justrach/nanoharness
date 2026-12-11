// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import Foundation

private final class SwipeLexiconBundleToken {}

/// Compact, lazy-loaded word frequency lexicon backed by `en_swipe_words.txt`.
final class SwipeLexicon: @unchecked Sendable {
    struct Entry: Sendable {
        let word: String
        let letters: [Character]
        let uniqueConsecutive: [Character]
        let repeatChars: Set<Character>
        let letterSet: Set<Character>
        let freqCost: Float
        let rank: Int
    }

    static let shared: SwipeLexicon = {
        if let url = SwipeLexicon.locateLexiconURL(),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            let words = text
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !words.isEmpty {
                return SwipeLexicon(words: words)
            }
        }
        return SwipeLexicon(words: SwipeLexicon.minimalFallbackWords)
    }()

    private let lock = NSLock()
    private var entriesByFirstLetter: [Character: [Entry]] = [:]
    private var entryByWord: [String: Entry] = [:]
    private var orderedWords: [Entry] = []
    private var totalCount = 0
    private var lexiconGeneration: UInt64 = 0
    private var cachedWordStartMass: [Double]?
    private var cachedPrefixMass: (prefix: String, mass: [Double]?)?

    init(words: [String]) {
        buildIndex(from: words)
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalCount
    }

    func contains(_ word: String) -> Bool {
        let lower = word.lowercased()
        lock.lock()
        defer { lock.unlock() }
        return entryByWord[lower] != nil
    }

    func entry(for word: String) -> Entry? {
        let lower = word.lowercased()
        lock.lock()
        defer { lock.unlock() }
        return entryByWord[lower]
    }

    func entries(startingWith firstLetter: Character) -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entriesByFirstLetter[firstLetter] ?? []
    }

    func prefixCompletions(for prefix: String, limit: Int = 5) -> [String] {
        let lower = prefix.lowercased()
        guard let first = lower.first, first >= "a", first <= "z", lower.count >= 2 else { return [] }
        lock.lock()
        let bucket = entriesByFirstLetter[first] ?? []
        lock.unlock()

        var hits: [Entry] = []
        for entry in bucket where entry.word.count > lower.count && entry.word.hasPrefix(lower) {
            hits.append(entry)
            if hits.count >= limit * 4 { break }
        }
        hits.sort { $0.rank < $1.rank }
        return hits.prefix(limit).map(\.word)
    }

    func candidates(forLength length: Int, firstLetters: [Character]) -> [Entry] {
        let minLen = max(2, length - 1)
        let maxLen = length + 1
        lock.lock()
        var out: [Entry] = []
        for ch in firstLetters {
            guard let bucket = entriesByFirstLetter[ch] else { continue }
            for entry in bucket where entry.word.count >= minLen && entry.word.count <= maxLen && !entry.word.contains("'") {
                out.append(entry)
            }
        }
        lock.unlock()
        return out
    }

    /// Returns Zipf-weighted next-letter mass across ASCII `'a'...'z'` after `prefix`.
    func nextLetterMass(after prefix: String) -> [Double]? {
        let lower = prefix.lowercased()
        guard lower.allSatisfy({ $0 >= "a" && $0 <= "z" }) else { return nil }

        if lower.isEmpty {
            lock.lock()
            if let cached = cachedWordStartMass {
                lock.unlock()
                return cached
            }
            let gen = lexiconGeneration
            let snapshot = orderedWords
            lock.unlock()

            var mass = [Double](repeating: 0, count: 26)
            var total: Double = 0
            for entry in snapshot {
                guard let first = entry.letters.first,
                      let ascii = first.asciiValue, ascii >= 97, ascii <= 122 else { continue }
                let w = 1.0 / pow(1.0 + Double(entry.rank), 1.05)
                mass[Int(ascii) - 97] += w
                total += w
            }
            guard total > 0 else { return nil }

            lock.lock()
            if lexiconGeneration == gen && cachedWordStartMass == nil {
                cachedWordStartMass = mass
            }
            let result = cachedWordStartMass ?? mass
            lock.unlock()
            return result
        }

        guard let first = lower.first else { return nil }
        lock.lock()
        if let cached = cachedPrefixMass, cached.prefix == lower {
            let result = cached.mass
            lock.unlock()
            return result
        }
        let gen = lexiconGeneration
        let bucket = entriesByFirstLetter[first] ?? []
        lock.unlock()

        var mass = [Double](repeating: 0, count: 26)
        var total: Double = 0
        let prefixLen = lower.count
        for entry in bucket where entry.word.count > prefixLen && entry.word.hasPrefix(lower) {
            let idx = entry.word.index(entry.word.startIndex, offsetBy: prefixLen)
            let ch = entry.word[idx]
            guard let ascii = ch.asciiValue, ascii >= 97, ascii <= 122 else { continue }
            let w = 1.0 / pow(1.0 + Double(entry.rank), 1.05)
            mass[Int(ascii) - 97] += w
            total += w
        }
        let result: [Double]? = total > 0 ? mass : nil

        lock.lock()
        if lexiconGeneration == gen {
            cachedPrefixMass = (lower, result)
        }
        lock.unlock()
        return result
    }

    /// Registers custom user words (e.g. replacement targets) so swipe typing can match them.
    func registerCustomWords(_ words: [String]) {
        guard !words.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var added = false
        for raw in words {
            let w = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let entry = Self.makeEntry(word: w, rank: 120) else { continue }
            guard entryByWord[w] == nil, let first = entry.uniqueConsecutive.first else { continue }
            entryByWord[w] = entry
            orderedWords.append(entry)
            entriesByFirstLetter[first, default: []].append(entry)
            totalCount += 1
            added = true
        }
        if added {
            lexiconGeneration &+= 1
            cachedWordStartMass = nil
            cachedPrefixMass = nil
        }
    }

    private func buildIndex(from words: [String]) {
        var grouped: [Character: [Entry]] = [:]
        var map: [String: Entry] = [:]
        var all: [Entry] = []
        map.reserveCapacity(words.count)
        all.reserveCapacity(words.count)
        var built = 0
        for (idx, raw) in words.enumerated() {
            let w = raw.lowercased()
            guard let entry = Self.makeEntry(word: w, rank: idx) else { continue }
            guard map[w] == nil, let first = entry.uniqueConsecutive.first else { continue }
            grouped[first, default: []].append(entry)
            map[w] = entry
            all.append(entry)
            built += 1
        }
        lock.lock()
        entriesByFirstLetter = grouped
        entryByWord = map
        orderedWords = all
        totalCount = built
        lexiconGeneration &+= 1
        cachedWordStartMass = nil
        cachedPrefixMass = nil
        lock.unlock()
    }

    private static func makeEntry(word: String, rank: Int) -> Entry? {
        var letters: [Character] = []
        letters.reserveCapacity(word.count)
        for ch in word where ch >= "a" && ch <= "z" {
            letters.append(ch)
        }
        guard !letters.isEmpty else { return nil }
        var collapsed: [Character] = []
        collapsed.reserveCapacity(letters.count)
        var repeats: Set<Character> = []
        for ch in letters {
            if collapsed.last == ch {
                repeats.insert(ch)
            } else {
                collapsed.append(ch)
            }
        }
        let cost = Float(0.46 * log(1.0 + Double(max(0, rank))))
        return Entry(
            word: word,
            letters: letters,
            uniqueConsecutive: collapsed,
            repeatChars: repeats,
            letterSet: Set(collapsed),
            freqCost: cost,
            rank: rank
        )
    }

    private static func locateLexiconURL() -> URL? {
        let bundles = [Bundle(for: SwipeLexiconBundleToken.self), Bundle.main] + Bundle.allBundles
        for bundle in bundles {
            if let url = bundle.url(forResource: "en_swipe_words", withExtension: "txt") {
                return url
            }
        }
        return nil
    }

    private static let minimalFallbackWords: [String] = [
        "the", "and", "you", "that", "was", "for", "are", "with", "his", "they",
        "this", "have", "from", "one", "had", "word", "but", "not", "what", "all",
        "were", "when", "your", "can", "said", "there", "use", "each", "which", "she",
        "hello", "world", "quick", "thanks", "swipe", "good", "too", "off", "see", "been",
    ]
}
