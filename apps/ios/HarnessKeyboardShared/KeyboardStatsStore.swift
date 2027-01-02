import Foundation

struct KeyboardStatsTotals: Codable, Equatable, Sendable {
    var wordsTyped: Int = 0
    var wordsSwiped: Int = 0
    var wordsDictated: Int = 0
    var charactersTyped: Int = 0
    var autocorrectionsApplied: Int = 0
    var autocorrectionsReverted: Int = 0
    var dictationSessions: Int = 0
    var dictationSeconds: Double = 0
    var translationsCount: Int = 0

    var totalWords: Int {
        wordsTyped + wordsSwiped + wordsDictated
    }

    mutating func merge(with other: KeyboardStatsTotals) {
        wordsTyped = max(wordsTyped, other.wordsTyped)
        wordsSwiped = max(wordsSwiped, other.wordsSwiped)
        wordsDictated = max(wordsDictated, other.wordsDictated)
        charactersTyped = max(charactersTyped, other.charactersTyped)
        autocorrectionsApplied = max(autocorrectionsApplied, other.autocorrectionsApplied)
        autocorrectionsReverted = max(autocorrectionsReverted, other.autocorrectionsReverted)
        dictationSessions = max(dictationSessions, other.dictationSessions)
        dictationSeconds = max(dictationSeconds, other.dictationSeconds)
        translationsCount = max(translationsCount, other.translationsCount)
    }
}

struct KeyboardStatsSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let maxDailyDays = 90

    var schemaVersion: Int = Self.currentSchemaVersion
    var updatedAt: TimeInterval = Date().timeIntervalSince1970
    var totals: KeyboardStatsTotals = KeyboardStatsTotals()
    var daily: [String: KeyboardStatsTotals] = [:]

    var totalWords: Int { totals.totalWords }

    var activeDays: Int {
        daily.values.filter { $0.totalWords > 0 || $0.charactersTyped > 0 || $0.dictationSessions > 0 }.count
    }

    var estimatedMinutesSaved: Double {
        // Compared to 38 WPM mobile tap typing baseline: ~140 WPM dictation, ~55 WPM swipe.
        let dictationSaved = Double(totals.wordsDictated) * (1.0 / 38.0 - 1.0 / 140.0)
        let swipeSaved = Double(totals.wordsSwiped) * (1.0 / 38.0 - 1.0 / 55.0)
        return max(0, dictationSaved + swipeSaved)
    }

    var autocorrectAcceptRate: Double? {
        guard totals.autocorrectionsApplied > 0 else { return nil }
        let kept = max(0, totals.autocorrectionsApplied - totals.autocorrectionsReverted)
        return Double(kept) / Double(totals.autocorrectionsApplied)
    }

    func currentStreakDays(referenceDate: Date = Date(), calendar: Calendar = .current) -> Int {
        var streak = 0
        var day = calendar.startOfDay(for: referenceDate)

        // Allow today to still be idle if yesterday had activity.
        let todayKey = Self.dayKey(for: day, calendar: calendar)
        if !hasActivity(on: todayKey) {
            guard let prev = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = prev
        }

        while true {
            let key = Self.dayKey(for: day, calendar: calendar)
            guard hasActivity(on: key) else { break }
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = prev
        }
        return streak
    }

    func sortedDailyKeysDescending() -> [String] {
        daily.keys.sorted(by: >)
    }

    private func hasActivity(on dayKey: String) -> Bool {
        guard let bucket = daily[dayKey] else { return false }
        return bucket.totalWords > 0 || bucket.charactersTyped > 0 || bucket.dictationSessions > 0
    }

    static func dayKey(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }
}

/// Thread-safe, cross-process store persisting keyboard typing, swipe, autocorrect, and
/// dictation metrics to the shared App Group container (`KeyboardStats.json`) with JSON, CSV,
/// Markdown export, and restore/merge support.
final class KeyboardStatsStore: @unchecked Sendable {
    enum StatsError: Error, LocalizedError {
        case unsupportedSchema(Int)

        var errorDescription: String? {
            switch self {
            case .unsupportedSchema(let v):
                "Unsupported stats backup schema version \(v)."
            }
        }
    }

    static let shared = KeyboardStatsStore()

    private let fileURL: URL
    private let lock = NSLock()
    private var current: KeyboardStatsSnapshot
    private var pendingSaveWork: DispatchWorkItem?
    private var lastLoadedModificationDate: Date?
    private var hasUnflushedLocalMutation = false

    /// Counts JSON file reads after init. Tests use this to pin the hot path.
    private(set) var testingDiskLoadCount = 0
    /// When true, every mutation rereads the file, matching the pre-fix path.
    var testingForceReloadEveryMutation = false

    init(fileURL: URL = KeyboardAppGroup.statsFileURL) {
        self.fileURL = fileURL
        self.current = Self.load(from: fileURL) ?? KeyboardStatsSnapshot()
        self.lastLoadedModificationDate = Self.modificationDate(of: fileURL)
        self.testingDiskLoadCount = 0
    }

    func snapshot(reloadFromDisk: Bool = false) -> KeyboardStatsSnapshot {
        lock.lock()
        defer { lock.unlock() }
        if reloadFromDisk, let disk = Self.load(from: fileURL) {
            current = disk
        }
        return current
    }

    func recordCharacter(at date: Date = Date(), debounced: Bool = true) {
        KeyboardLatency.measure(.stats) {
            mutate(at: date, debounced: debounced) { totals, bucket in
                totals.charactersTyped += 1
                bucket.charactersTyped += 1
            }
        }
    }

    func recordTypedWord(at date: Date = Date()) {
        mutate(at: date, debounced: true) { totals, bucket in
            totals.wordsTyped += 1
            bucket.wordsTyped += 1
        }
    }

    func recordSwipedWord(at date: Date = Date()) {
        mutate(at: date, debounced: false) { totals, bucket in
            totals.wordsSwiped += 1
            bucket.wordsSwiped += 1
        }
    }

    func recordAutocorrectionApplied(at date: Date = Date()) {
        mutate(at: date, debounced: false) { totals, bucket in
            totals.autocorrectionsApplied += 1
            bucket.autocorrectionsApplied += 1
        }
    }

    func recordAutocorrectionReverted(at date: Date = Date()) {
        mutate(at: date, debounced: false) { totals, bucket in
            totals.autocorrectionsReverted += 1
            bucket.autocorrectionsReverted += 1
        }
    }

    func recordDictation(words: Int, durationSeconds: Double, translated: Bool, at date: Date = Date()) {
        let clampedWords = max(0, words)
        let clampedDur = max(0, durationSeconds)
        mutate(at: date, debounced: false) { totals, bucket in
            totals.wordsDictated += clampedWords
            totals.dictationSessions += 1
            totals.dictationSeconds += clampedDur
            if translated {
                totals.translationsCount += 1
            }

            bucket.wordsDictated += clampedWords
            bucket.dictationSessions += 1
            bucket.dictationSeconds += clampedDur
            if translated {
                bucket.translationsCount += 1
            }
        }
    }

    func flush() {
        lock.lock()
        pendingSaveWork?.cancel()
        pendingSaveWork = nil
        hasUnflushedLocalMutation = false
        let snap = current
        let url = fileURL
        lock.unlock()
        Self.write(snap, to: url)
        lock.lock()
        lastLoadedModificationDate = Self.modificationDate(of: url)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        pendingSaveWork?.cancel()
        pendingSaveWork = nil
        hasUnflushedLocalMutation = false
        current = KeyboardStatsSnapshot()
        let snap = current
        let url = fileURL
        lock.unlock()
        Self.write(snap, to: url)
        lock.lock()
        lastLoadedModificationDate = Self.modificationDate(of: url)
        lock.unlock()
    }

    // MARK: - Export & Import

    func exportJSONData(reloadFromDisk: Bool = true) throws -> Data {
        let snap = snapshot(reloadFromDisk: reloadFromDisk)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snap)
    }

    func exportCSVString(reloadFromDisk: Bool = true) -> String {
        let snap = snapshot(reloadFromDisk: reloadFromDisk)
        var lines = [
            "date,total_words,typed_words,swiped_words,dictated_words,characters_typed,autocorrections_applied,autocorrections_reverted,dictation_sessions,dictation_seconds,translations"
        ]
        for day in snap.daily.keys.sorted() {
            let d = snap.daily[day] ?? KeyboardStatsTotals()
            lines.append(
                "\(day),\(d.totalWords),\(d.wordsTyped),\(d.wordsSwiped),\(d.wordsDictated),\(d.charactersTyped),\(d.autocorrectionsApplied),\(d.autocorrectionsReverted),\(d.dictationSessions),\(String(format: "%.1f", d.dictationSeconds)),\(d.translationsCount)"
            )
        }
        return lines.joined(separator: "\n")
    }

    func exportMarkdownSummary(reloadFromDisk: Bool = true) -> String {
        let snap = snapshot(reloadFromDisk: reloadFromDisk)
        let rateStr = snap.autocorrectAcceptRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
        let mins = String(format: "%.1f", snap.estimatedMinutesSaved)
        return """
        # CodeGraff Keyboard Stats

        - **Total words:** \(snap.totalWords) (\(snap.totals.wordsTyped) typed, \(snap.totals.wordsSwiped) swiped, \(snap.totals.wordsDictated) dictated)
        - **Dictation sessions:** \(snap.totals.dictationSessions) (\(Int(snap.totals.dictationSeconds.rounded()))s audio, \(snap.totals.translationsCount) translated)
        - **Autocorrect acceptance:** \(rateStr) (\(snap.totals.autocorrectionsApplied) applied / \(snap.totals.autocorrectionsReverted) reverted)
        - **Active streak:** \(snap.currentStreakDays()) day(s) across \(snap.activeDays) active day(s)
        - **Estimated time saved:** \(mins) min
        """
    }

    @discardableResult
    func importJSONData(_ data: Data, merge: Bool) throws -> KeyboardStatsSnapshot {
        let imported = try JSONDecoder().decode(KeyboardStatsSnapshot.self, from: data)
        guard imported.schemaVersion >= 1, imported.schemaVersion <= KeyboardStatsSnapshot.currentSchemaVersion else {
            throw StatsError.unsupportedSchema(imported.schemaVersion)
        }

        lock.lock()
        pendingSaveWork?.cancel()
        pendingSaveWork = nil
        if merge {
            var mergedDaily = current.daily
            for (day, bucket) in imported.daily {
                var existing = mergedDaily[day] ?? KeyboardStatsTotals()
                existing.merge(with: bucket)
                mergedDaily[day] = existing
            }
            let keysToKeep = Array(mergedDaily.keys.sorted(by: >).prefix(KeyboardStatsSnapshot.maxDailyDays))
            var trimmedDaily: [String: KeyboardStatsTotals] = [:]
            for k in keysToKeep {
                trimmedDaily[k] = mergedDaily[k]
            }

            var mergedTotals = current.totals
            mergedTotals.merge(with: imported.totals)
            current = KeyboardStatsSnapshot(
                schemaVersion: KeyboardStatsSnapshot.currentSchemaVersion,
                updatedAt: max(current.updatedAt, imported.updatedAt),
                totals: mergedTotals,
                daily: trimmedDaily
            )
        } else {
            current = imported
        }
        let result = current
        let url = fileURL
        lock.unlock()

        Self.write(result, to: url)
        lock.lock()
        lastLoadedModificationDate = Self.modificationDate(of: url)
        hasUnflushedLocalMutation = false
        lock.unlock()
        return result
    }

    // MARK: - Persistence Helpers

    private func mutate(
        at date: Date,
        debounced: Bool,
        transform: (inout KeyboardStatsTotals, inout KeyboardStatsTotals) -> Void
    ) {
        let day = KeyboardStatsSnapshot.dayKey(for: date)
        lock.lock()
        reloadFromDiskIfNeededLocked()
        var bucket = current.daily[day] ?? KeyboardStatsTotals()
        transform(&current.totals, &bucket)
        current.daily[day] = bucket
        current.updatedAt = Date().timeIntervalSince1970

        if current.daily.count > KeyboardStatsSnapshot.maxDailyDays {
            let keep = Set(current.daily.keys.sorted(by: >).prefix(KeyboardStatsSnapshot.maxDailyDays))
            current.daily = current.daily.filter { keep.contains($0.key) }
        }

        let snapshot = current
        let url = fileURL

        if debounced {
            hasUnflushedLocalMutation = true
            pendingSaveWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.flush()
            }
            pendingSaveWork = work
            lock.unlock()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6, execute: work)
        } else {
            pendingSaveWork?.cancel()
            pendingSaveWork = nil
            hasUnflushedLocalMutation = false
            lock.unlock()
            Self.write(snapshot, to: url)
            lock.lock()
            lastLoadedModificationDate = Self.modificationDate(of: url)
            lock.unlock()
        }
    }

    private func reloadFromDiskIfNeededLocked() {
        if testingForceReloadEveryMutation {
            testingDiskLoadCount += 1
            if let disk = Self.load(from: fileURL) {
                current = disk
                lastLoadedModificationDate = Self.modificationDate(of: fileURL)
            }
            return
        }
        let diskMTime = Self.modificationDate(of: fileURL)
        let pending = pendingSaveWork != nil || hasUnflushedLocalMutation
        guard KeyboardStatsPersistence.shouldReloadFromDisk(
            hasUnflushedLocalMutation: pending,
            diskModificationDate: diskMTime,
            lastLoadedModificationDate: lastLoadedModificationDate
        ) else { return }
        testingDiskLoadCount += 1
        if let disk = Self.load(from: fileURL) {
            current = disk
            lastLoadedModificationDate = diskMTime
        }
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
    }

    private static func load(from url: URL) -> KeyboardStatsSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(KeyboardStatsSnapshot.self, from: data)
    }

    private static func write(_ snapshot: KeyboardStatsSnapshot, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
