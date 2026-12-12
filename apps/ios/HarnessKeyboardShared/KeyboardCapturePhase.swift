import Foundation

enum KeyboardCapturePhase: Equatable {
    case idle
    case armed
    case starting
    case recording(viaWarmHost: Bool)
    case transcribing
    case translating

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
