import Darwin
import Foundation
import os

/// Instruments signposts and cheap launch/memory probes for the keyboard extension.
/// Intervals show up under subsystem `harness.codegraff.ios`, category `keyboard`.
enum KeyboardLatency {
    enum Span: String {
        case launch = "keyboard.launch"
        case keyDown = "key.down"
        case haptic = "key.haptic"
        case insert = "key.insert"
        case suggestions = "key.suggestions"
        case stats = "key.stats"
        case draw = "key.draw"
    }

    private static let signposter = OSSignposter(subsystem: "harness.codegraff.ios", category: "keyboard")
    private static let log = Logger(subsystem: "harness.codegraff.ios", category: "keyboard")

    static func begin(_ span: Span) -> OSSignpostIntervalState {
        signposter.beginInterval(span.rawValue)
    }

    static func end(_ span: Span, _ state: OSSignpostIntervalState) {
        signposter.endInterval(span.rawValue, state)
    }

    @inline(__always)
    static func measure<T>(_ span: Span, _ body: () throws -> T) rethrows -> T {
        let state = begin(span)
        defer { end(span, state) }
        return try body()
    }

    static func availableMemoryBytes() -> UInt64 {
        UInt64(os_proc_available_memory())
    }

    static func logLaunch(durationMs: Double, availableMemoryBytes: UInt64) {
        log.info("keyboard launch \(durationMs, format: .fixed(precision: 1)) ms, available \(availableMemoryBytes) bytes")
    }
}

/// When the stats store should reread `KeyboardStats.json`. Reloading on every
/// character was a main-thread disk + JSON decode on the insert path.
nonisolated enum KeyboardStatsPersistence {
    static func shouldReloadFromDisk(
        hasUnflushedLocalMutation: Bool,
        diskModificationDate: Date?,
        lastLoadedModificationDate: Date?
    ) -> Bool {
        guard !hasUnflushedLocalMutation else { return false }
        guard let diskModificationDate else { return false }
        guard let lastLoaded = lastLoadedModificationDate else { return true }
        return diskModificationDate > lastLoaded
    }
}

/// Touch-down work that must happen before any `UITextDocumentProxy` read so the
/// click, haptic and key highlight are not blocked on IPC to the host.
nonisolated enum KeyboardTouchDownSchedule {
    static var playsFeedbackBeforeTextProxyRead: Bool { true }
    static var usesCachedDocumentPrefixForTargeting: Bool { true }
}

/// Layout/redraw identity for the key plane. Timestamps used for double-tap
/// Shift/space are excluded so a Space tap does not rebuild the whole plane.
nonisolated struct KeyboardVisualKeyState: Equatable, Sendable {
    var page: KeyboardPage
    var shift: KeyboardShiftState
}
