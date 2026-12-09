// Rules behind the queued-attachment editor's confirm control and its image
// previews, kept out of the view so tests can drive them.

import Foundation

/// The confirm control in the header (#434). It saves a changed draft and
/// closes an unchanged one; either waits while a picked photo is still being
/// read, because the draft doesn't hold that photo yet.
struct QueuedEditorConfirm: Equatable {
    enum Action: Equatable { case save, close }

    let action: Action
    let enabled: Bool

    static func resolve(changed: Bool, canConfirm: Bool, saving: Bool,
                        loadingPhotos: Int) -> QueuedEditorConfirm {
        QueuedEditorConfirm(action: changed ? .save : .close,
                            enabled: !saving && loadingPhotos == 0 && (!changed || canConfirm))
    }

    /// The footer line while picked photos load, or nil when none are.
    static func loadingLine(_ loadingPhotos: Int) -> String? {
        switch loadingPhotos {
        case ...0: nil
        case 1: "Adding the photo…"
        default: "Adding \(loadingPhotos) photos…"
        }
    }
}

/// What the image cache says about one queued image, without the image.
enum QueuedPreviewRead: Equatable {
    case loading, loaded, error
}

/// What a queued image's thumbnail shows (#437).
enum QueuedPreviewPhase: Equatable {
    case loading, loaded, failed
}

/// Per-path preview state for the editor. The shared cache reports a failed
/// read only during its retry back-off and as "loading" after it, although
/// nothing is loading then; so a failure sticks here until the read succeeds
/// or the person asks for a retry. A retry waits for the cache to accept the
/// read (it declines during back-off), then follows that attempt.
struct QueuedPreviewTracker: Equatable {
    private enum Retry: Equatable {
        /// Asked for; the cache hasn't started the read yet.
        case waiting
        /// The cache is reading.
        case attempting
    }

    private var failed: Set<String> = []
    private var retries: [String: Retry] = [:]

    init() {}

    /// How long a retry may go unsettled before it counts as failed again.
    static let retryTimeout: TimeInterval = 30

    /// The footer line for `count` failed previews, or nil when none failed.
    /// One line, to fit the sheet. The image itself stays attached: only its
    /// preview couldn't be read.
    static func failureLine(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: "Couldn't load the preview from your computer. Tap to retry."
        default: "Couldn't load \(count) previews from your computer. Tap to retry."
        }
    }

    func phase(_ path: String, read: QueuedPreviewRead) -> QueuedPreviewPhase {
        if read == .loaded { return .loaded }
        if retries[path] != nil { return .loading }
        if read == .error || failed.contains(path) { return .failed }
        return .loading
    }

    /// Record what the cache reports for `path` now.
    mutating func observe(_ path: String, read: QueuedPreviewRead) {
        switch (read, retries[path]) {
        case (.loaded, _):
            failed.remove(path)
            retries[path] = nil
        case (.error, .waiting?):
            break  // Still the earlier failure, inside the cache's back-off.
        case (.error, _):
            failed.insert(path)
            retries[path] = nil
        case (.loading, .waiting?):
            retries[path] = .attempting
        case (.loading, _):
            break
        }
    }

    /// The person asked to try `path` again.
    mutating func retry(_ path: String) {
        failed.remove(path)
        retries[path] = .waiting
    }

    /// Whether a retry of `path` is still waiting for the cache to start it.
    func isWaiting(_ path: String) -> Bool { retries[path] == .waiting }

    /// Whether a retry of `path` hasn't settled.
    func isRetrying(_ path: String) -> Bool { retries[path] != nil }

    /// A retry that never settled counts as failed again, so Retry comes back.
    mutating func giveUp(_ path: String) {
        guard retries.removeValue(forKey: path) != nil else { return }
        failed.insert(path)
    }

    /// Paths showing as failed among `paths`, given each one's read.
    func failedCount(_ paths: [String], read: (String) -> QueuedPreviewRead) -> Int {
        paths.filter { phase($0, read: read($0)) == .failed }.count
    }
}
