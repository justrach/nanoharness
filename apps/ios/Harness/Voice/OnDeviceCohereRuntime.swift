// In-process Cohere Transcribe 2.0 (Nano and 2B) runtime backed by CohereASRKit (nanoattention).
// Uses Metal 4 (+ MPP NAX on Apple10+ iOS 26+ devices) with automatic Metal 3 fallback.

import CohereASRKit
import Foundation

typealias OnDeviceMetalCapability = CohereDeviceCapability
typealias OnDeviceCohereRuntimeError = CohereASRError

final class OnDeviceCohereRuntime: @unchecked Sendable {
    static var libraryVersion: String {
        CohereTranscriber.libraryVersion
    }

    private let transcriber: CohereTranscriber

    init(configuration: CohereTranscriber.Configuration = .init()) {
        self.transcriber = CohereTranscriber(configuration: configuration)
    }

    func unloadAsync() {
        transcriber.unloadAsync()
    }

    func unload() async {
        await transcriber.unload()
    }

    func warmUp(checkpointDir: URL, modelId: String) async {
        try? await transcriber.warmUp(checkpointDirectory: checkpointDir, modelKey: modelId)
    }

    func supportsTimestamps(checkpointDir: URL, modelId: String) async -> Bool {
        (try? await transcriber.supportsTimestamps(checkpointDirectory: checkpointDir, modelKey: modelId)) ?? false
    }

    func transcribe(
        pcm16Data: Data,
        checkpointDir: URL,
        modelId: String,
        timestamps: Bool = false
    ) async throws -> OnDeviceTranscriptionResult {
        let out = try await transcriber.transcribe(
            pcm16: pcm16Data,
            checkpointDirectory: checkpointDir,
            modelKey: modelId,
            options: CohereTranscribeOptions(
                language: .auto,
                mode: .clean,
                punctuation: true,
                timestamps: timestamps
            )
        )
        return OnDeviceTranscriptionResult(
            text: out.text,
            verdict: out.isEmpty ? "silent" : "speech",
            backendName: out.backendName,
            deviceName: out.deviceName,
            elapsedMs: out.elapsedMilliseconds
        )
    }
}

@MainActor
final class OnDeviceCohereManager: OnDeviceDictationEngine {
    static let shared = OnDeviceCohereManager()

    let store: OnDeviceCohereStore
    let runtime: OnDeviceCohereRuntime
    private(set) var lastBackendSummary: String?

    init(
        store: OnDeviceCohereStore? = nil,
        runtime: OnDeviceCohereRuntime = OnDeviceCohereRuntime()
    ) {
        self.store = store ?? OnDeviceCohereStore()
        self.runtime = runtime
    }

    var hardwareSummary: String {
        if let lastBackendSummary, !lastBackendSummary.isEmpty {
            return "\(CohereDeviceCapability.current().deviceName) · Active: \(lastBackendSummary)"
        }
        return CohereDeviceCapability.current().summaryLabel
    }

    func dictationStatus(modelId: String) -> HostDictationStatus {
        store.status(modelId: modelId)
    }

    func downloadDictationModel(modelId: String) async throws -> HostDictationStatus {
        try await store.startDownload(modelId: modelId)
    }

    func cancelDictationDownload(modelId: String) async -> HostDictationStatus {
        await store.cancelDownload(modelId: modelId)
    }

    func removeDictationModel(modelId: String) async -> HostDictationStatus {
        await runtime.unload()
        lastBackendSummary = nil
        return await store.removeModel(modelId: modelId)
    }

    func warmUp(modelId: String) async {
        guard let dir = store.installedCheckpointDirectory(for: modelId) else { return }
        await runtime.warmUp(checkpointDir: dir, modelId: modelId)
    }

    func transcribeAudio(pcm16Data: Data, modelId: String) async throws -> OnDeviceTranscriptionResult {
        guard let dir = store.installedCheckpointDirectory(for: modelId) else {
            throw CohereASRError.openFailed("Model \(modelId) is not downloaded.")
        }
        let result = try await runtime.transcribe(pcm16Data: pcm16Data, checkpointDir: dir, modelId: modelId)
        lastBackendSummary = result.backendName
        return result
    }

    func unloadModel() {
        runtime.unloadAsync()
    }
}
