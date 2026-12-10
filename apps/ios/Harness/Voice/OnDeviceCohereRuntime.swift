// In-process Cohere Transcribe 2.0 (Nano and 2B) runtime over CCohereASR (libcohere.a).
// Uses Metal 4 (+ MPP NAX on Apple10+ iOS 26+ devices) with automatic Metal 3 fallback.

import CCohereASR
import Foundation
import Metal
import os
import UIKit

struct OnDeviceMetalCapability: Equatable, Sendable {
    let deviceName: String
    let recommendedWorkingSetBytes: UInt64
    let availableMemoryBytes: UInt64
    let supportsMetal4: Bool
    let supportsApple10: Bool

    static var isMetalSupported: Bool {
        MTLCreateSystemDefaultDevice() != nil
    }

    static func processAvailableMemoryBytes() -> UInt64 {
        #if !targetEnvironment(simulator)
        return UInt64(os_proc_available_memory())
        #else
        return 0
        #endif
    }

    static func current() -> OnDeviceMetalCapability {
        guard let device = MTLCreateSystemDefaultDevice() else {
            return OnDeviceMetalCapability(
                deviceName: "Unavailable",
                recommendedWorkingSetBytes: 0,
                availableMemoryBytes: 0,
                supportsMetal4: false,
                supportsApple10: false
            )
        }
        var m4 = false
        var apple10 = false
        #if !targetEnvironment(simulator)
        if #available(iOS 26.0, *) {
            if let famM4 = MTLGPUFamily(rawValue: 5002) {
                m4 = device.supportsFamily(famM4)
            }
            if let famA10 = MTLGPUFamily(rawValue: 1010) {
                apple10 = device.supportsFamily(famA10)
            }
        }
        #endif
        return OnDeviceMetalCapability(
            deviceName: device.name,
            recommendedWorkingSetBytes: UInt64(device.recommendedMaxWorkingSetSize),
            availableMemoryBytes: processAvailableMemoryBytes(),
            supportsMetal4: m4,
            supportsApple10: apple10
        )
    }

    var summaryLabel: String {
        if deviceName == "Unavailable" { return "Metal unavailable" }
        #if targetEnvironment(simulator)
        return "\(deviceName) · Simulator Metal 3"
        #else
        if supportsMetal4 && supportsApple10 {
            return "\(deviceName) · Metal 4 + MPP ready"
        } else if supportsMetal4 {
            return "\(deviceName) · Metal 4 ready"
        } else {
            return "\(deviceName) · Metal 3"
        }
        #endif
    }
}

enum OnDeviceCohereRuntimeError: LocalizedError {
    case openFailed(String)
    case transcribeFailed(String)
    case emptyAudio

    var errorDescription: String? {
        switch self {
        case .openFailed(let detail):
            return detail.isEmpty ? "Could not load on-device Cohere model." : "Could not load Cohere model: \(detail)"
        case .transcribeFailed(let detail):
            return detail.isEmpty ? "On-device transcription failed." : "Transcription failed: \(detail)"
        case .emptyAudio:
            return "No audio samples captured."
        }
    }
}

final class OnDeviceCohereRuntime: @unchecked Sendable {
    static var libraryVersion: String {
        String(cString: cohere_asr_version())
    }

    private let queue = DispatchQueue(label: "harness.cohere.metal", qos: .userInitiated)
    private var modelPtr: OpaquePointer?
    private var loadedModelId: String?
    private var activeDeviceName: String = ""
    private var activeBackendName: String = ""
    private var activeWorkingSetBytes: UInt64 = 0
    private var lastUnloadTimeNs: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        let memObserver = center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.unloadAsync()
        }
        let bgObserver = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.unloadAsync()
        }
        observers = [memObserver, bgObserver]
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        if let modelPtr {
            cohere_asr_close(modelPtr)
        }
    }

    func unloadAsync() {
        queue.async { [weak self] in
            self?.closeLoadedModelOnQueue()
        }
    }

    func unload() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [weak self] in
                self?.closeLoadedModelOnQueue()
                cont.resume()
            }
        }
    }

    func warmUp(checkpointDir: URL, modelId: String) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [weak self] in
                _ = try? self?.ensureLoadedOnQueue(checkpointDir: checkpointDir, modelId: modelId)
                cont.resume()
            }
        }
    }

    func transcribe(
        pcm16Data: Data,
        checkpointDir: URL,
        modelId: String
    ) async throws -> OnDeviceTranscriptionResult {
        guard pcm16Data.count >= 2 else {
            throw OnDeviceCohereRuntimeError.emptyAudio
        }
        return try await withCheckedThrowingContinuation { cont in
            queue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: OnDeviceCohereRuntimeError.transcribeFailed("Runtime released"))
                    return
                }
                do {
                    let result = try self.transcribeOnQueue(
                        pcm16Data: pcm16Data,
                        checkpointDir: checkpointDir,
                        modelId: modelId
                    )
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func closeLoadedModelOnQueue() {
        if let ptr = modelPtr {
            cohere_asr_close(ptr)
            modelPtr = nil
            lastUnloadTimeNs = DispatchTime.now().uptimeNanoseconds
        }
        loadedModelId = nil
        activeDeviceName = ""
        activeBackendName = ""
        activeWorkingSetBytes = 0
    }

    private func ensureLoadedOnQueue(checkpointDir: URL, modelId: String) throws -> OpaquePointer {
        if let ptr = modelPtr, loadedModelId == modelId {
            return ptr
        }
        closeLoadedModelOnQueue()

        let weightsPath = checkpointDir.appendingPathComponent("model.safetensors").path
        let attrs = try? FileManager.default.attributesOfItem(atPath: weightsPath)
        let weightsBytes = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        if weightsBytes > 0 {
            let requiredBytes = weightsBytes + 300_000_000
            var available = OnDeviceMetalCapability.processAvailableMemoryBytes()
            let recentlyUnloaded = lastUnloadTimeNs > 0 &&
                (DispatchTime.now().uptimeNanoseconds &- lastUnloadTimeNs) < 1_000_000_000
            if recentlyUnloaded && available > 0 && available < requiredBytes {
                for _ in 0..<20 {
                    Thread.sleep(forTimeInterval: 0.025)
                    available = OnDeviceMetalCapability.processAvailableMemoryBytes()
                    if available >= requiredBytes {
                        break
                    }
                }
            }
            if available > 0 && available < requiredBytes {
                let needMiB = requiredBytes / (1024 * 1024)
                let availMiB = available / (1024 * 1024)
                throw OnDeviceCohereRuntimeError.openFailed(
                    "Not enough free memory on this device to load this model (need ~\(needMiB) MiB free, \(availMiB) MiB available; try Cohere Transcribe Nano)."
                )
            }
        }

        guard let opened = checkpointDir.path.withCString({ cohere_asr_open($0) }) else {
            let detail = String(cString: cohere_asr_last_error())
            throw OnDeviceCohereRuntimeError.openFailed(detail)
        }
        modelPtr = opened
        loadedModelId = modelId
        activeDeviceName = String(cString: cohere_asr_device_name(opened))
        activeBackendName = String(cString: cohere_asr_backend_name(opened))
        activeWorkingSetBytes = cohere_asr_available_memory_bytes(opened)
        return opened
    }

    private func transcribeOnQueue(
        pcm16Data: Data,
        checkpointDir: URL,
        modelId: String
    ) throws -> OnDeviceTranscriptionResult {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let model = try ensureLoadedOnQueue(checkpointDir: checkpointDir, modelId: modelId)
        let samples = Self.pcm16ToFloat32(pcm16Data)
        guard !samples.isEmpty else {
            throw OnDeviceCohereRuntimeError.emptyAudio
        }

        var outText: UnsafeMutablePointer<CChar>?
        let rc: Int32 = "auto".withCString { langPtr in
            "clean".withCString { modePtr in
                var opts = CohereAsrOptions(
                    language: langPtr,
                    mode: modePtr,
                    punctuation: 1
                )
                return samples.withUnsafeBufferPointer { buf in
                    cohere_asr_transcribe(model, buf.baseAddress, buf.count, &opts, &outText)
                }
            }
        }

        guard rc == 0 else {
            let detail = String(cString: cohere_asr_last_error())
            throw OnDeviceCohereRuntimeError.transcribeFailed(detail)
        }

        let text: String
        if let outText {
            text = String(cString: outText).trimmingCharacters(in: .whitespacesAndNewlines)
            cohere_asr_free_text(outText)
        } else {
            text = ""
        }

        let elapsedNs = DispatchTime.now().uptimeNanoseconds &- t0
        let elapsedMs = Int(elapsedNs / 1_000_000)
        return OnDeviceTranscriptionResult(
            text: text,
            verdict: text.isEmpty ? "silent" : "speech",
            backendName: activeBackendName,
            deviceName: activeDeviceName,
            elapsedMs: elapsedMs
        )
    }

    private static func pcm16ToFloat32(_ data: Data) -> [Float] {
        let count = data.count / 2
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let lo = UInt16(raw[i * 2])
                let hi = UInt16(raw[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                out[i] = Float(sample) / 32768.0
            }
        }
        return out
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
            return "\(OnDeviceMetalCapability.current().deviceName) · Active: \(lastBackendSummary)"
        }
        return OnDeviceMetalCapability.current().summaryLabel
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
            throw OnDeviceCohereRuntimeError.openFailed("Model \(modelId) is not downloaded.")
        }
        let result = try await runtime.transcribe(pcm16Data: pcm16Data, checkpointDir: dir, modelId: modelId)
        lastBackendSummary = result.backendName
        return result
    }

    func unloadModel() {
        runtime.unloadAsync()
    }
}
