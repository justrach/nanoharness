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
    static let modelId = "parakeet-unified-en-0.6b"
    static let modelTitle = "NVIDIA Parakeet Unified English 0.6B"
    static let fileName = "parakeet-unified-en-0.6b-Q8_0.gguf"
    static let sha256 = "4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795"
    static let modelBytes: UInt64 = 731_357_568
    static let convertedBytes: UInt64 = 765_278_974
    static let engineTag = "nanoattention-0.3.5"

    static func resolveProvider(storedRaw: String?) -> TranscriptionProvider {
        storedRaw == TranscriptionProvider.appleSpeech.rawValue ? .appleSpeech : .desktopParakeet
    }

    private static func isMacHost(_ device: DeviceRow) -> Bool {
        guard device.canHostSessions else { return false }
        let p = device.platform.lowercased()
        return p == "macos" || p == "darwin"
    }

    static func selectHost(
        chatHostId: String?,
        devices: [DeviceRow],
        online: (String) -> Bool
    ) -> HostSelection {
        let macs = devices.filter(isMacHost)
        if let chatHostId, let match = macs.first(where: { $0.id == chatHostId && online($0.id) }) {
            return HostSelection(status: .readyHost, deviceId: match.id)
        }
        if let firstOnline = macs.first(where: { online($0.id) }) {
            return HostSelection(status: .readyHost, deviceId: firstOnline.id)
        }
        if let chatHostId, let offlineMatch = macs.first(where: { $0.id == chatHostId }) {
            return HostSelection(status: .offlineHost, deviceId: offlineMatch.id)
        }
        if let firstOffline = macs.first {
            return HostSelection(status: .offlineHost, deviceId: firstOffline.id)
        }
        return HostSelection(status: .noMacHost, deviceId: nil)
    }

    static func hostAction(status: HostDictationStatus) -> HostDictationAction {
        if !status.platformSupported || !status.workerAvailable {
            return .unsupported
        }
        switch status.phase {
        case "downloading", "checking", "installing":
            return .waitDownload
        default:
            break
        }
        return status.installed ? .listen : .needsDownload
    }

    static func failureMessage(_ error: Error, deviceName: String) -> String {
        if let relayError = error as? RelayError {
            switch relayError {
            case .hostOffline, .notConnected:
                return "\(deviceName) is offline. Wake it to transcribe with Parakeet, or switch to Apple Speech."
            case .timeout:
                return "\(deviceName) didn't respond in time. Try again or switch to Apple Speech."
            case .rpc(let message):
                if message.localizedCaseInsensitiveContains("unknown method") {
                    return "Update Harness on \(deviceName) to use Parakeet transcription, or switch to Apple Speech."
                }
                return message
            }
        }
        return describeUserFacingError(error)
    }
}

enum VoiceCaptureRules {
    static let sampleRate: Int = 16_000
    static let minTakeSamples: Int = 3_200
    static let maxTakeSamples: Int = 1_920_000
    static let maxAudioBytes: Int = 3_840_000
    static let maxChunkBytes: Int = 480_000
    static let silenceThresholdMs: Int64 = 1_400

    static func chunks(for pcm16Data: Data) -> [Data] {
        guard !pcm16Data.isEmpty else { return [] }
        var out: [Data] = []
        out.reserveCapacity((pcm16Data.count + maxChunkBytes - 1) / maxChunkBytes)
        var offset = 0
        while offset < pcm16Data.count {
            let end = min(offset + maxChunkBytes, pcm16Data.count)
            out.append(Data(pcm16Data[offset..<end]))
            offset = end
        }
        return out
    }

    static func isSilent(pcm16Data: Data) -> Bool {
        let sampleCount = pcm16Data.count / 2
        guard sampleCount >= minTakeSamples else { return true }
        var sumSquares: Double = 0
        pcm16Data.withUnsafeBytes { raw in
            var idx = 0
            while idx + 1 < raw.count {
                let lo = UInt16(raw[idx])
                let hi = UInt16(raw[idx + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                let norm = Double(sample) / 32768.0
                sumSquares += norm * norm
                idx += 2
            }
        }
        let rms = sqrt(sumSquares / Double(sampleCount))
        return rms < 0.008
    }

    static func shouldAutoSendRemote(
        heardSpeech: Bool,
        silenceElapsedMs: Int64,
        thresholdMs: Int64 = silenceThresholdMs
    ) -> Bool {
        heardSpeech && silenceElapsedMs >= thresholdMs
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
