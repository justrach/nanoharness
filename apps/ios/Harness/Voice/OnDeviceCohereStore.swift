// Local checkpoint manager for on-device Cohere Transcribe 2.0 (Nano and 2B) on iOS,
// backed by CohereASRKit.CohereModelStore while preserving Harness's Application Support layout.

import CohereASRKit
import Foundation

typealias OnDeviceCohereFileSpec = CohereFileSpec
typealias OnDeviceCohereModelSpec = CohereModelSpec
typealias OnDeviceCohereStoreError = CohereModelStoreError

extension CohereModelSpec {
    static let cohereNano = CohereModelSpec.nano
    static let cohere2B = CohereModelSpec.twoB

    static func forId(_ modelId: String) -> CohereModelSpec? {
        builtIn(id: modelId)
    }
}

@MainActor
final class OnDeviceCohereStore {
    let baseDirectory: URL
    private let underlying: CohereModelStore

    init(
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default,
        sessionConfiguration: URLSessionConfiguration = .default
    ) {
        let dir = baseDirectory ?? Self.defaultBaseDirectory()
        self.baseDirectory = dir
        self.underlying = CohereModelStore(
            baseDirectory: dir,
            fileManager: fileManager,
            sessionConfiguration: sessionConfiguration
        )
    }

    nonisolated static func defaultBaseDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("Harness", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent("dictation", isDirectory: true)
    }

    func modelDirectory(for modelId: String) -> URL {
        underlying.modelDirectory(for: modelId)
    }

    func stagingDirectory(for modelId: String) -> URL {
        underlying.stagingDirectory(for: modelId)
    }

    func installedCheckpointDirectory(for modelId: String) -> URL? {
        guard let spec = CohereModelSpec.forId(modelId) else { return nil }
        return underlying.installedCheckpointDirectory(for: spec)
    }

    func isInstalled(modelId: String) -> Bool {
        guard let spec = CohereModelSpec.forId(modelId) else { return false }
        return underlying.isInstalled(spec)
    }

    func isInstalled(spec: CohereModelSpec) -> Bool {
        underlying.isInstalled(spec)
    }

    static func verifyMarkerText(
        _ text: String,
        weightsBytes: UInt64?,
        configBytes: UInt64?,
        spec: CohereModelSpec
    ) -> Bool {
        CohereModelStore.verifyMarkerText(text, weightsBytes: weightsBytes, configBytes: configBytes, spec: spec)
    }

    func status(modelId: String) -> HostDictationStatus {
        guard let spec = CohereModelSpec.forId(modelId) else {
            return HostDictationStatus(
                platformSupported: false,
                workerAvailable: false,
                modelId: modelId,
                title: nil,
                installed: false,
                phase: "idle",
                partBytes: 0,
                totalBytes: 0,
                convertedBytes: nil,
                failure: "Unsupported model \(modelId)"
            )
        }
        return mapStatus(underlying.status(for: spec))
    }

    func startDownload(modelId: String) async throws -> HostDictationStatus {
        guard let spec = CohereModelSpec.forId(modelId) else {
            throw CohereModelStoreError.unsupportedModel(modelId)
        }
        let s = try await underlying.startDownload(spec)
        return mapStatus(s)
    }

    func cancelDownload(modelId: String) async -> HostDictationStatus {
        _ = await underlying.cancelDownload(modelId: modelId)
        return status(modelId: modelId)
    }

    func removeModel(modelId: String) async -> HostDictationStatus {
        _ = await underlying.removeModel(modelId: modelId)
        return status(modelId: modelId)
    }

    private func mapStatus(_ s: CohereModelStatus) -> HostDictationStatus {
        HostDictationStatus(
            platformSupported: CohereDeviceCapability.isMetalSupported,
            workerAvailable: true,
            modelId: s.modelId,
            title: s.title,
            installed: s.installed,
            phase: s.phase.rawValue,
            partBytes: s.downloadedBytes,
            totalBytes: s.totalBytes,
            convertedBytes: s.totalBytes,
            failure: s.failure
        )
    }
}
