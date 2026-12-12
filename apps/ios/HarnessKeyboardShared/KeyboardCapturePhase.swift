import Foundation

enum KeyboardCapturePhase: Equatable {
    case idle
    case armed
    case starting
    case recording(viaWarmHost: Bool)
    case transcribing
    case translating

    static func localStartup(hasAudio: Bool) -> Self {
        hasAudio ? .recording(viaWarmHost: false) : .starting
    }

    static func watchdogExpired(after delay: Duration) async -> Bool {
        do { try await Task.sleep(for: delay) } catch { return false }
        return !Task.isCancelled
    }

    /// Prefer a full recording over partial preview words. Cancellation is never a retry.
    @MainActor
    static func recognize(settled: String, primary: () async throws -> String,
                          retry: () async throws -> String) async throws -> String {
        var failure: Error?
        for isRetry in [false, true] {
            try Task.checkCancellation()
            do {
                let text = try await (isRetry ? retry() : primary())
                try Task.checkCancellation()
                if !DictationTextFormatter.tidy(text).isEmpty { return text }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if failure == nil { failure = error }
            }
        }
        try Task.checkCancellation()
        if !DictationTextFormatter.tidy(settled).isEmpty { return settled }
        if let failure { throw failure }
        return ""
    }

    var isUIActive: Bool {
        switch self {
        case .starting, .recording, .transcribing, .translating:
            true
        case .idle, .armed:
            false
        }
    }

    /// Appends local PCM, including the stop flush, and reports whether it feeds the live preview.
    func appendLocalSamples(to writer: StreamingWavFileWriter?, pcm16Data: Data, peak: Float) -> Bool {
        let updatesLivePreview: Bool
        switch self {
        case .armed, .recording(viaWarmHost: false):
            updatesLivePreview = true
        case .transcribing:
            updatesLivePreview = false
        case .idle, .starting, .recording(viaWarmHost: true), .translating:
            return false
        }
        // A write failure must not suppress the live preview during active local capture.
        try? writer?.append(pcm16Data: pcm16Data, peak: peak)
        return updatesLivePreview
    }
}
