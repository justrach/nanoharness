import Foundation
import Observation

@MainActor
@Observable
final class KeyboardStatsBackup {
    enum BackupError: Error, LocalizedError {
        case noFolderLinked
        case invalidBackupFolder

        var errorDescription: String? {
            switch self {
            case .noFolderLinked:
                "No backup folder linked yet."
            case .invalidBackupFolder:
                "Could not access the linked backup folder. Please re-link it."
            }
        }
    }

    static let shared = KeyboardStatsBackup()

    static let jsonFilename = "codegraff-keyboard-stats.json"
    static let csvFilename = "codegraff-keyboard-stats.csv"

    private enum Keys {
        static let bookmark = "kb.stats.backupBookmark.v1"
        static let folderName = "kb.stats.backupFolderName.v1"
        static let autoBackup = "kb.stats.autoBackupEnabled.v1"
        static let lastBackupAt = "kb.stats.lastBackupAt.v1"
        static let lastError = "kb.stats.lastBackupError.v1"
    }

    private let defaults: UserDefaults
    private let statsStore: KeyboardStatsStore

    private(set) var linkedFolderName: String?
    private(set) var lastBackupAt: TimeInterval
    private(set) var lastBackupError: String?
    var autoBackupEnabled: Bool {
        didSet {
            defaults.set(autoBackupEnabled, forKey: Keys.autoBackup)
        }
    }

    var isFolderLinked: Bool {
        defaults.data(forKey: Keys.bookmark) != nil
    }

    init(
        defaults: UserDefaults = .standard,
        statsStore: KeyboardStatsStore = .shared
    ) {
        self.defaults = defaults
        self.statsStore = statsStore
        self.linkedFolderName = defaults.string(forKey: Keys.folderName)
        self.lastBackupAt = defaults.double(forKey: Keys.lastBackupAt)
        self.lastBackupError = defaults.string(forKey: Keys.lastError)
        if defaults.object(forKey: Keys.autoBackup) == nil {
            self.autoBackupEnabled = true
        } else {
            self.autoBackupEnabled = defaults.bool(forKey: Keys.autoBackup)
        }
    }

    func linkFolder(url: URL) throws {
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
            if didStart { url.stopAccessingSecurityScopedResource() }
        }

        let bookmark = try url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let name = url.lastPathComponent.isEmpty ? "Backup Folder" : url.lastPathComponent
        defaults.set(bookmark, forKey: Keys.bookmark)
        defaults.set(name, forKey: Keys.folderName)
        defaults.removeObject(forKey: Keys.lastError)
        linkedFolderName = name
        lastBackupError = nil

        try writeFiles(to: url, now: Date().timeIntervalSince1970)
    }

    func unlinkFolder() {
        defaults.removeObject(forKey: Keys.bookmark)
        defaults.removeObject(forKey: Keys.folderName)
        defaults.removeObject(forKey: Keys.lastError)
        linkedFolderName = nil
        lastBackupError = nil
    }

    @discardableResult
    func saveBackupNow(now: TimeInterval = Date().timeIntervalSince1970) throws -> URL {
        guard let bookmarkData = defaults.data(forKey: Keys.bookmark) else {
            throw BackupError.noFolderLinked
        }

        var isStale = false
        let folderURL: URL
        do {
            folderURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            recordError(BackupError.invalidBackupFolder.localizedDescription)
            throw BackupError.invalidBackupFolder
        }

        let didStart = folderURL.startAccessingSecurityScopedResource()
        defer {
            if didStart { folderURL.stopAccessingSecurityScopedResource() }
        }

        if isStale,
           let refreshed = try? folderURL.bookmarkData(
               options: .minimalBookmark,
               includingResourceValuesForKeys: nil,
               relativeTo: nil
           ) {
            defaults.set(refreshed, forKey: Keys.bookmark)
        }

        do {
            try writeFiles(to: folderURL, now: now)
            return folderURL
        } catch {
            recordError(error.localizedDescription)
            throw error
        }
    }

    @discardableResult
    func autoBackupIfNeeded() -> Bool {
        guard autoBackupEnabled, isFolderLinked else { return false }
        let snap = statsStore.snapshot(reloadFromDisk: true)
        if lastBackupAt > 0, snap.updatedAt <= lastBackupAt {
            return false
        }
        return (try? saveBackupNow()) != nil
    }

    private func writeFiles(to folderURL: URL, now: TimeInterval) throws {
        let jsonData = try statsStore.exportJSONData(reloadFromDisk: true)
        let csvData = Data(statsStore.exportCSVString(reloadFromDisk: false).utf8)

        let jsonURL = folderURL.appendingPathComponent(Self.jsonFilename)
        let csvURL = folderURL.appendingPathComponent(Self.csvFilename)

        try coordinatedWrite(jsonData, to: jsonURL)
        try coordinatedWrite(csvData, to: csvURL)

        defaults.set(now, forKey: Keys.lastBackupAt)
        defaults.removeObject(forKey: Keys.lastError)
        lastBackupAt = now
        lastBackupError = nil
    }

    private func coordinatedWrite(_ data: Data, to targetURL: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: targetURL, options: .forReplacing, error: &coordinationError) { actualURL in
            do {
                try data.write(to: actualURL, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    private func recordError(_ message: String) {
        defaults.set(message, forKey: Keys.lastError)
        lastBackupError = message
    }
}
