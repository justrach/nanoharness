// Parakeet (Mac) transcription picker types, shared rules, audio bounds,
// and ControlRpc transport protocol over DeviceRelayClient.
//
// Test-author phase: types, signatures, and failing stubs only.

import Foundation

enum TranscriptionProvider: String, CaseIterable, Codable, Sendable, Equatable {
    case desktopParakeet = "parakeet"
    case desktopCohere = "cohere"
    case desktopCohere2B = "cohere-2b"
    case localCohere = "cohere-local"
    case localCohere2B = "cohere-2b-local"
    case appleSpeech = "apple"

    static let storageKey = "voiceTranscriptionProvider.v1"

    var label: String {
        switch self {
        case .desktopParakeet: return "Parakeet (Mac)"
        case .desktopCohere: return "Cohere Transcribe (Mac)"
        case .desktopCohere2B: return "Cohere Transcribe 2.0 · 2B (Mac)"
        case .localCohere: return "Cohere Transcribe (On-device)"
        case .localCohere2B: return "Cohere Transcribe 2.0 · 2B (On-device)"
        case .appleSpeech: return "Apple Speech"
        }
    }

    var shortName: String {
        switch self {
        case .desktopParakeet: return "Parakeet"
        case .desktopCohere: return "Cohere Transcribe"
        case .desktopCohere2B: return "Cohere 2.0 (2B)"
        case .localCohere: return "Cohere (On-device)"
        case .localCohere2B: return "Cohere 2B (On-device)"
        case .appleSpeech: return "Apple Speech"
        }
    }

    var modelId: String? {
        switch self {
        case .desktopParakeet: return VoiceTranscriptionRules.modelId
        case .desktopCohere, .localCohere: return VoiceTranscriptionRules.cohereModelId
        case .desktopCohere2B, .localCohere2B: return VoiceTranscriptionRules.cohere2BModelId
        case .appleSpeech: return nil
        }
    }

    var defaultBytes: UInt64 {
        switch self {
        case .desktopParakeet: return VoiceTranscriptionRules.modelBytes
        case .desktopCohere, .localCohere: return VoiceTranscriptionRules.cohereModelBytes
        case .desktopCohere2B, .localCohere2B: return VoiceTranscriptionRules.cohere2BModelBytes
        case .appleSpeech: return 0
        }
    }

    var isDesktopHost: Bool {
        switch self {
        case .desktopParakeet, .desktopCohere, .desktopCohere2B: return true
        case .localCohere, .localCohere2B, .appleSpeech: return false
        }
    }

    var isOnDeviceLocal: Bool {
        switch self {
        case .localCohere, .localCohere2B: return true
        case .desktopParakeet, .desktopCohere, .desktopCohere2B, .appleSpeech: return false
        }
    }

    var usesPcmCapture: Bool {
        isDesktopHost || isOnDeviceLocal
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

    static let cohereModelId = "cohere-transcribe-2.0-nano"
    static let cohereModelTitle = "Cohere Transcribe 2.0 Nano (14 languages)"
    static let cohereModelFileName = "model.safetensors"
    static let cohereWeightsSha256 = "32f9d8a6f586f5972cc31357ef2125c3f9e48d97b935bd5c834154883da48c62"
    static let cohereModelBytes: UInt64 = 472_493_568
    static let cohereConvertedBytes: UInt64 = 472_661_154
    static let cohereEngineTag = "nanoattention-cohere-1"

    static let cohere2BModelId = "cohere-transcribe-2.0"
    static let cohere2BModelTitle = "Cohere Transcribe 2.0 (2B, 14 languages)"
    static let cohere2BModelFileName = "model.safetensors"
    static let cohere2BWeightsSha256 = "a63681352815930f00908af476b94e99c1813e0f9067be6f131626bc30c364f9"
    static let cohere2BModelBytes: UInt64 = 2_398_041_920
    static let cohere2BConvertedBytes: UInt64 = 2_398_209_519
    static let cohere2BEngineTag = "nanoattention-cohere-2"

    static func formatBytes(_ bytes: UInt64) -> String {
        if bytes >= 1_000_000_000 {
            let gb = Double(bytes) / 1_000_000_000.0
            return String(format: "%.1f GB", gb)
        }
        let mb = max(1, Int((bytes + 500_000) / 1_000_000))
        return "\(mb) MB"
    }

    static func formatProgress(partBytes: UInt64, totalBytes: UInt64) -> String {
        let total = max(totalBytes, 1)
        if total >= 1_000_000_000 {
            let partGb = Double(partBytes) / 1_000_000_000.0
            let totalGb = Double(total) / 1_000_000_000.0
            return String(format: "%.2f of %.1f GB", partGb, totalGb)
        }
        let partMb = partBytes / 1_000_000
        let totalMb = max(1, Int((total + 500_000) / 1_000_000))
        return "\(partMb) of \(totalMb) MB"
    }

    static func resolveProvider(storedRaw: String?) -> TranscriptionProvider {
        switch storedRaw {
        case TranscriptionProvider.appleSpeech.rawValue:
            return .appleSpeech
        case TranscriptionProvider.desktopParakeet.rawValue:
            return .desktopParakeet
        case TranscriptionProvider.desktopCohere.rawValue:
            return .desktopCohere
        case TranscriptionProvider.desktopCohere2B.rawValue:
            return .desktopCohere2B
        case TranscriptionProvider.localCohere.rawValue:
            return .localCohere
        case TranscriptionProvider.localCohere2B.rawValue:
            return .localCohere2B
        default:
            return .localCohere
        }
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

    static func failureMessage(
        _ error: Error,
        deviceName: String,
        provider: TranscriptionProvider = .desktopParakeet
    ) -> String {
        let name = provider.shortName
        if let relayError = error as? RelayError {
            switch relayError {
            case .hostOffline, .notConnected:
                return "\(deviceName) is offline. Wake it to transcribe with \(name), or switch to Apple Speech."
            case .timeout:
                return "\(deviceName) didn't respond in time. Try again or switch to Apple Speech."
            case .rpc(let message):
                if message.localizedCaseInsensitiveContains("unknown method") {
                    return "Update CodeGraff on \(deviceName) to use \(name) transcription, or switch to Apple Speech."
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

struct OnDeviceTranscriptionResult: Equatable, Sendable {
    var text: String
    var verdict: String
    var backendName: String
    var deviceName: String
    var elapsedMs: Int
}

@MainActor
protocol OnDeviceDictationEngine: AnyObject {
    var hardwareSummary: String { get }
    func dictationStatus(modelId: String) -> HostDictationStatus
    func downloadDictationModel(modelId: String) async throws -> HostDictationStatus
    func cancelDictationDownload(modelId: String) async -> HostDictationStatus
    func removeDictationModel(modelId: String) async -> HostDictationStatus
    func warmUp(modelId: String) async
    func transcribeAudio(pcm16Data: Data, modelId: String) async throws -> OnDeviceTranscriptionResult
    func unloadModel()
}

extension OnDeviceDictationEngine {
    func warmUp(modelId: String) async {}
}

@MainActor
protocol DesktopDictationTransport: AnyObject {
    func dictationStatus(deviceId: String, modelId: String?) async throws -> HostDictationStatus
    func downloadDictationModel(deviceId: String, modelId: String?) async throws -> HostDictationStatus
    func cancelDictationDownload(deviceId: String, modelId: String?) async throws -> HostDictationStatus
    func removeDictationModel(deviceId: String, modelId: String?) async throws -> HostDictationStatus
    func stageAudioChunk(deviceId: String, takeId: String, seq: Int, audioBase64: String) async throws
    func transcribeAudio(
        deviceId: String,
        takeId: String?,
        audioBase64: String?,
        format: String,
        sampleRate: Int,
        modelId: String?
    ) async throws -> TranscribeAudioReply
}
