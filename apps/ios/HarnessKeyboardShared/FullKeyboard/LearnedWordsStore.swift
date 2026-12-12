import Foundation

/// Persists words the user explicitly kept via the left `"typed"` suggestion slot and
/// corrections they reverted via Backspace so autocorrect stops rewriting intentional terms.
final class LearnedWordsStore: @unchecked Sendable {
    static let shared = LearnedWordsStore()
    static let maxStoredWords = 1_500

    private enum Keys {
        static let keptWords = "kb.autocorrect.keptWords.v1"
        static let rejectedCorrections = "kb.autocorrect.rejected.v1"
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var keptOrder: [String] = []
    private var keptSet: Set<String> = []
    private var rejectedOrder: [String] = []
    private var rejectedSet: Set<String> = []

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: KeyboardAppGroup.suiteName) ?? .standard
        load()
    }

    var allKeptWords: [String] {
        lock.lock()
        defer { lock.unlock() }
        return keptOrder
    }

    func containsKept(_ word: String) -> Bool {
        let key = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        return keptSet.contains(key)
    }

    func isRejected(_ original: String) -> Bool {
        let key = original.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        return rejectedSet.contains(key)
    }

    func learnKept(_ word: String) {
        let cleaned = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = cleaned.lowercased()
        guard !key.isEmpty else { return }
        lock.lock()
        if let existing = keptOrder.firstIndex(where: { $0.lowercased() == key }) {
            keptOrder.remove(at: existing)
        }
        keptOrder.append(cleaned)
        keptSet.insert(key)
        if keptOrder.count > Self.maxStoredWords {
            let dropped = keptOrder.removeFirst()
            keptSet.remove(dropped.lowercased())
        }
        let snapshot = keptOrder
        lock.unlock()
        defaults.set(snapshot, forKey: Keys.keptWords)
    }

    func rejectCorrection(for original: String) {
        let key = original.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        lock.lock()
        if let existing = rejectedOrder.firstIndex(of: key) {
            rejectedOrder.remove(at: existing)
        }
        rejectedOrder.append(key)
        rejectedSet.insert(key)
        if rejectedOrder.count > Self.maxStoredWords {
            let dropped = rejectedOrder.removeFirst()
            rejectedSet.remove(dropped)
        }
        let snapshot = rejectedOrder
        lock.unlock()
        defaults.set(snapshot, forKey: Keys.rejectedCorrections)
    }

    func reset() {
        lock.lock()
        keptOrder.removeAll()
        keptSet.removeAll()
        rejectedOrder.removeAll()
        rejectedSet.removeAll()
        lock.unlock()
        defaults.removeObject(forKey: Keys.keptWords)
        defaults.removeObject(forKey: Keys.rejectedCorrections)
    }

    private func load() {
        let savedKept = defaults.stringArray(forKey: Keys.keptWords) ?? []
        let savedRejected = defaults.stringArray(forKey: Keys.rejectedCorrections) ?? []
        lock.lock()
        keptOrder = savedKept
        keptSet = Set(savedKept.map { $0.lowercased() })
        rejectedOrder = savedRejected
        rejectedSet = Set(savedRejected.map { $0.lowercased() })
        lock.unlock()
    }
}
