// Parakeet (Mac) transcription picker types, shared rules, audio bounds,
// and ControlRpc transport protocol over DeviceRelayClient.
//
// Test-author phase: types, signatures, and failing stubs only.

import Foundation

enum TranscriptionProvider: String, CaseIterable, Codable, Sendable, Equatable {
    case desktopParakeet = "parakeet"
    case appleSpeech = "apple"

    static let storageKey = "voiceTranscriptionProvider.v1"

    var label: String {
        switch self {
        case .desktopParakeet: return "Parakeet (Mac)"
        case .appleSpeech: return "Apple Speech"
        }
    }

    static func resolve(storedRaw: String?) -> TranscriptionProvider {
        VoiceTranscriptionRules.resolveProvider(storedRaw: storedRaw)
    }
}

struct HostDictationStatus: Codable, Equatable, Sendable {
    var platformSupported: Bool
    var workerAvailable: Bool
    var modelId: String
    var title: String?
    var installed: Bool
    var phase: String
    var partBytes: UInt64
    var totalBytes: UInt64
    var convertedBytes: UInt64?
    var failure: String?
}

struct TranscribeAudioReply: Codable, Equatable, Sendable {
    var text: String
    var verdict: String
}

enum HostSelectionStatus: String, Equatable, Sendable {
    case readyHost
    case offlineHost
    case noMacHost
}

struct HostSelection: Equatable, Sendable {
    var status: HostSelectionStatus
    var deviceId: String?
}

enum HostDictationAction: String, Equatable, Sendable {
    case listen
    case waitDownload
    case needsDownload
    case unsupported
}

enum VoiceTranscriptionRules {
    // Stubbed catalog constants; parity test checks against transcription.json.
    static let modelId = ""
    static let modelTitle = ""
    static let fileName = ""
    static let sha256 = ""
    static let modelBytes: UInt64 = 0
    static let convertedBytes: UInt64 = 0
    static let engineTag = ""

    /// Stub: returns `.appleSpeech` until implemented.
    static func resolveProvider(storedRaw: String?) -> TranscriptionProvider {
        _ = storedRaw
        return .appleSpeech
    }

    /// Stub: returns `.noMacHost` until implemented.
    static func selectHost(
        chatHostId: String?,
        devices: [DeviceRow],
        online: (String) -> Bool
    ) -> HostSelection {
        _ = chatHostId
        _ = devices
        _ = online
        return HostSelection(status: .noMacHost, deviceId: nil)
    }

    /// Stub: returns `.unsupported` until implemented.
    static func hostAction(status: HostDictationStatus) -> HostDictationAction {
        _ = status
        return .unsupported
    }

    /// Stub: returns empty string until implemented.
    static func failureMessage(_ error: Error, deviceName: String) -> String {
        _ = error
        _ = deviceName
        return ""
    }
}

enum VoiceCaptureRules {
    static let sampleRate: Int = 0
    static let minTakeSamples: Int = 0
    static let maxTakeSamples: Int = 0
    static let maxAudioBytes: Int = 0
    static let maxChunkBytes: Int = 0
    static let silenceThresholdMs: Int64 = 0

    static func chunks(for pcm16Data: Data) -> [Data] {
        _ = pcm16Data
        return []
    }

    static func isSilent(pcm16Data: Data) -> Bool {
        _ = pcm16Data
        return true
    }
}

@MainActor
protocol DesktopDictationTransport: AnyObject {
    func dictationStatus(deviceId: String) async throws -> HostDictationStatus
    func downloadDictationModel(deviceId: String) async throws -> HostDictationStatus
    func cancelDictationDownload(deviceId: String) async throws -> HostDictationStatus
    func removeDictationModel(deviceId: String) async throws -> HostDictationStatus
    func stageAudioChunk(deviceId: String, takeId: String, seq: Int, audioBase64: String) async throws
    func transcribeAudio(
        deviceId: String,
        takeId: String?,
        audioBase64: String?,
        format: String,
        sampleRate: Int
    ) async throws -> TranscribeAudioReply
}
