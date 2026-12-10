import XCTest
@testable import Harness

@MainActor
private final class MockDesktopDictationTransport: DesktopDictationTransport {
    var statusQueue: [Result<HostDictationStatus, Error>] = []
    var downloadReply: Result<HostDictationStatus, Error>?
    var cancelReply: Result<HostDictationStatus, Error>?
    var removeReply: Result<HostDictationStatus, Error>?
    var transcribeReply: Result<TranscribeAudioReply, Error> = .success(
        TranscribeAudioReply(text: "mock transcript", verdict: "speech")
    )

    var statusCalls: [String] = []
    var downloadCalls: [String] = []
    var cancelCalls: [String] = []
    var removeCalls: [String] = []
    var statusModelIds: [String?] = []
    var downloadModelIds: [String?] = []
    var cancelModelIds: [String?] = []
    var removeModelIds: [String?] = []
    var transcribeModelIds: [String?] = []
    var stagedChunks: [(deviceId: String, takeId: String, seq: Int, audioBase64: String)] = []
    var transcribeCalls: [(deviceId: String, takeId: String?, audioBase64: String?, format: String, sampleRate: Int)] = []

    var onDictationStatus: ((String) async throws -> HostDictationStatus)?
    var onDownloadModel: ((String) async throws -> HostDictationStatus)?
    var onTranscribeAudio: ((String, String?, String?, String, Int) async throws -> TranscribeAudioReply)?

    func dictationStatus(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        statusCalls.append(deviceId)
        statusModelIds.append(modelId)
        if let onDictationStatus {
            return try await onDictationStatus(deviceId)
        }
        if !statusQueue.isEmpty {
            return try statusQueue.removeFirst().get()
        }
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId ?? "parakeet-unified-en-0.6b",
            title: modelId == VoiceTranscriptionRules.cohereModelId
                ? VoiceTranscriptionRules.cohereModelTitle
                : VoiceTranscriptionRules.modelTitle,
            installed: false,
            phase: "idle",
            partBytes: 0,
            totalBytes: modelId == VoiceTranscriptionRules.cohereModelId ? 472_493_568 : 731_357_568,
            convertedBytes: modelId == VoiceTranscriptionRules.cohereModelId ? 472_661_154 : 765_278_974,
            failure: nil
        )
    }

    func downloadDictationModel(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        downloadCalls.append(deviceId)
        downloadModelIds.append(modelId)
        if let onDownloadModel {
            return try await onDownloadModel(deviceId)
        }
        if let downloadReply { return try downloadReply.get() }
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId ?? "parakeet-unified-en-0.6b",
            title: modelId == VoiceTranscriptionRules.cohereModelId
                ? VoiceTranscriptionRules.cohereModelTitle
                : VoiceTranscriptionRules.modelTitle,
            installed: false,
            phase: "downloading",
            partBytes: 100_000_000,
            totalBytes: modelId == VoiceTranscriptionRules.cohereModelId ? 472_493_568 : 731_357_568,
            convertedBytes: modelId == VoiceTranscriptionRules.cohereModelId ? 472_661_154 : 765_278_974,
            failure: nil
        )
    }

    func cancelDictationDownload(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        cancelCalls.append(deviceId)
        cancelModelIds.append(modelId)
        if let cancelReply { return try cancelReply.get() }
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId ?? "parakeet-unified-en-0.6b",
            title: modelId == VoiceTranscriptionRules.cohereModelId
                ? VoiceTranscriptionRules.cohereModelTitle
                : VoiceTranscriptionRules.modelTitle,
            installed: false,
            phase: "paused",
            partBytes: 100_000_000,
            totalBytes: modelId == VoiceTranscriptionRules.cohereModelId ? 472_493_568 : 731_357_568,
            convertedBytes: modelId == VoiceTranscriptionRules.cohereModelId ? 472_661_154 : 765_278_974,
            failure: nil
        )
    }

    func removeDictationModel(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        removeCalls.append(deviceId)
        removeModelIds.append(modelId)
        if let removeReply { return try removeReply.get() }
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId ?? "parakeet-unified-en-0.6b",
            title: modelId == VoiceTranscriptionRules.cohereModelId
                ? VoiceTranscriptionRules.cohereModelTitle
                : VoiceTranscriptionRules.modelTitle,
            installed: false,
            phase: "idle",
            partBytes: 0,
            totalBytes: modelId == VoiceTranscriptionRules.cohereModelId ? 472_493_568 : 731_357_568,
            convertedBytes: modelId == VoiceTranscriptionRules.cohereModelId ? 472_661_154 : 765_278_974,
            failure: nil
        )
    }

    func stageAudioChunk(deviceId: String, takeId: String, seq: Int, audioBase64: String) async throws {
        stagedChunks.append((deviceId, takeId, seq, audioBase64))
    }

    func transcribeAudio(
        deviceId: String,
        takeId: String?,
        audioBase64: String?,
        format: String,
        sampleRate: Int,
        modelId: String?
    ) async throws -> TranscribeAudioReply {
        transcribeCalls.append((deviceId, takeId, audioBase64, format, sampleRate))
        transcribeModelIds.append(modelId)
        if let onTranscribeAudio {
            return try await onTranscribeAudio(deviceId, takeId, audioBase64, format, sampleRate)
        }
        return try transcribeReply.get()
    }
}

@MainActor
private final class MockOnDeviceDictationEngine: OnDeviceDictationEngine {
    var hardwareSummary: String = "Apple A19 Pro GPU · Metal 4 + MPP ready"
    var statusQueue: [HostDictationStatus] = []
    var downloadReply: Result<HostDictationStatus, Error>?
    var cancelReply: HostDictationStatus?
    var removeReply: HostDictationStatus?
    var transcribeReply: Result<OnDeviceTranscriptionResult, Error> = .success(
        OnDeviceTranscriptionResult(
            text: "local metal 4 transcript",
            verdict: "speech",
            backendName: "metal4+mpp",
            deviceName: "Apple A19 Pro GPU",
            elapsedMs: 18
        )
    )

    var statusModelIds: [String] = []
    var downloadModelIds: [String] = []
    var cancelModelIds: [String] = []
    var removeModelIds: [String] = []
    var transcribeModelIds: [String] = []
    var unloadCount = 0

    func dictationStatus(modelId: String) -> HostDictationStatus {
        statusModelIds.append(modelId)
        if !statusQueue.isEmpty {
            return statusQueue.removeFirst()
        }
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: false,
            phase: "idle",
            partBytes: 0,
            totalBytes: OnDeviceCohereModelSpec.forId(modelId)?.totalBytes ?? 472_661_821,
            convertedBytes: OnDeviceCohereModelSpec.forId(modelId)?.totalBytes ?? 472_661_821,
            failure: nil
        )
    }

    func downloadDictationModel(modelId: String) async throws -> HostDictationStatus {
        downloadModelIds.append(modelId)
        if let downloadReply { return try downloadReply.get() }
        let total = OnDeviceCohereModelSpec.forId(modelId)?.totalBytes ?? 472_661_821
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: false,
            phase: "downloading",
            partBytes: 120_000_000,
            totalBytes: total,
            convertedBytes: total,
            failure: nil
        )
    }

    func cancelDictationDownload(modelId: String) async -> HostDictationStatus {
        cancelModelIds.append(modelId)
        if let cancelReply { return cancelReply }
        let total = OnDeviceCohereModelSpec.forId(modelId)?.totalBytes ?? 472_661_821
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: false,
            phase: "paused",
            partBytes: 120_000_000,
            totalBytes: total,
            convertedBytes: total,
            failure: nil
        )
    }

    func removeDictationModel(modelId: String) async -> HostDictationStatus {
        removeModelIds.append(modelId)
        if let removeReply { return removeReply }
        let total = OnDeviceCohereModelSpec.forId(modelId)?.totalBytes ?? 472_661_821
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: false,
            phase: "idle",
            partBytes: 0,
            totalBytes: total,
            convertedBytes: total,
            failure: nil
        )
    }

    func transcribeAudio(pcm16Data: Data, modelId: String) async throws -> OnDeviceTranscriptionResult {
        transcribeModelIds.append(modelId)
        return try transcribeReply.get()
    }

    func unloadModel() {
        unloadCount += 1
    }
}

@MainActor
final class VoiceTranscriptionTests: XCTestCase {
    private let mac1 = DeviceRow(id: "mac-1", name: "Mac mini", platform: "macos")
    private let mac2 = DeviceRow(id: "mac-2", name: "Studio Mac", platform: "macos")
    private let linux1 = DeviceRow(id: "linux-1", name: "Linux box", platform: "linux")

    private func makeStatus(
        platformSupported: Bool = true,
        workerAvailable: Bool = true,
        installed: Bool,
        phase: String,
        partBytes: UInt64 = 0
    ) -> HostDictationStatus {
        HostDictationStatus(
            platformSupported: platformSupported,
            workerAvailable: workerAvailable,
            modelId: "parakeet-unified-en-0.6b",
            title: "NVIDIA Parakeet Unified English 0.6B",
            installed: installed,
            phase: phase,
            partBytes: partBytes,
            totalBytes: 731_357_568,
            convertedBytes: 765_278_974,
            failure: nil
        )
    }

    func testDefaultProviderIsLocalCohereAndSavedOverrides() {
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: nil), .localCohere)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: ""), .localCohere)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: "unknown"), .localCohere)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: "parakeet"), .desktopParakeet)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: "cohere"), .desktopCohere)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: "cohere-2b"), .desktopCohere2B)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: "cohere-local"), .localCohere)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: "cohere-2b-local"), .localCohere2B)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: "apple"), .appleSpeech)
    }

    func testModelSizeAndProgressFormatting() {
        XCTAssertEqual(VoiceTranscriptionRules.formatBytes(472_493_568), "472 MB")
        XCTAssertEqual(VoiceTranscriptionRules.formatBytes(731_357_568), "731 MB")
        XCTAssertEqual(VoiceTranscriptionRules.formatBytes(2_398_041_920), "2.4 GB")
        XCTAssertEqual(VoiceTranscriptionRules.formatProgress(partBytes: 200_000_000, totalBytes: 472_493_568), "200 of 472 MB")
        XCTAssertEqual(VoiceTranscriptionRules.formatProgress(partBytes: 1_200_000_000, totalBytes: 2_398_041_920), "1.20 of 2.4 GB")
    }

    func testHostSelectionPrefersOnlineChatMac() {
        let onlineChat = VoiceTranscriptionRules.selectHost(
            chatHostId: "mac-2",
            devices: [linux1, mac1, mac2],
            online: { $0 == "mac-1" || $0 == "mac-2" }
        )
        XCTAssertEqual(onlineChat, HostSelection(status: .readyHost, deviceId: "mac-2"))

        let fallbackOnlineMac = VoiceTranscriptionRules.selectHost(
            chatHostId: "mac-2",
            devices: [linux1, mac1, mac2],
            online: { $0 == "mac-1" || $0 == "linux-1" }
        )
        XCTAssertEqual(fallbackOnlineMac, HostSelection(status: .readyHost, deviceId: "mac-1"))

        let offlineChatMac = VoiceTranscriptionRules.selectHost(
            chatHostId: "mac-2",
            devices: [linux1, mac1, mac2],
            online: { $0 == "linux-1" }
        )
        XCTAssertEqual(offlineChatMac, HostSelection(status: .offlineHost, deviceId: "mac-2"))

        let noMac = VoiceTranscriptionRules.selectHost(
            chatHostId: "linux-1",
            devices: [linux1],
            online: { _ in true }
        )
        XCTAssertEqual(noMac, HostSelection(status: .noMacHost, deviceId: nil))
    }

    func testNotInstalledEntersNeedsDownloadWithoutSilentFallback() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: false, phase: "idle"))]
        var appleSpeechStarted = false
        var captureStarted = false

        let manager = SessionVoiceManager(
            chatId: "chat-1",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: { captureStarted = true },
            startAppleSpeech: { appleSpeechStarted = true },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { _ in }

        XCTAssertEqual(manager.provider, .desktopParakeet)
        XCTAssertEqual(
            manager.phase,
            .needsDownload(hostId: "mac-2", hostName: "Studio Mac", totalBytes: 731_357_568)
        )
        XCTAssertFalse(appleSpeechStarted, "must never silently fall back to Apple Speech")
        XCTAssertFalse(captureStarted)
        XCTAssertEqual(transport.statusCalls, ["mac-2"])
    }

    func testDownloadModelOnHostPollsAndStartsListeningWhenInstalled() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [
            .success(makeStatus(installed: false, phase: "idle")),
            .success(makeStatus(installed: false, phase: "downloading", partBytes: 350_000_000)),
            .success(makeStatus(installed: true, phase: "installed", partBytes: 731_357_568)),
        ]
        transport.downloadReply = .success(
            makeStatus(installed: false, phase: "downloading", partBytes: 1_000_000)
        )
        var captureStarted = false

        let manager = SessionVoiceManager(
            chatId: "chat-1",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: { captureStarted = true },
            stopRemoteCapture: { Data() },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { _ in }
        XCTAssertEqual(
            manager.phase,
            .needsDownload(hostId: "mac-2", hostName: "Studio Mac", totalBytes: 731_357_568)
        )

        await manager.downloadModelOnHost()
        XCTAssertEqual(transport.downloadCalls, ["mac-2"])
        XCTAssertTrue(captureStarted)
        XCTAssertEqual(manager.phase, .listening(transcript: ""))
    }

    func testCancelHostDownloadStopsDownload() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [
            .success(makeStatus(installed: false, phase: "idle")),
            .success(makeStatus(installed: false, phase: "downloading", partBytes: 100_000_000)),
        ]
        transport.cancelReply = .success(
            makeStatus(installed: false, phase: "paused", partBytes: 100_000_000)
        )

        let manager = SessionVoiceManager(
            chatId: "chat-1",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { _ in }
        await manager.downloadModelOnHost()
        await manager.cancelHostDownload()

        XCTAssertEqual(transport.cancelCalls, ["mac-2"])
        XCTAssertEqual(
            manager.phase,
            .needsDownload(hostId: "mac-2", hostName: "Studio Mac", totalBytes: 731_357_568)
        )
    }

    func testSingleShotTranscriptionSendsPrompt() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        transport.transcribeReply = .success(TranscribeAudioReply(text: "Run all unit tests", verdict: "speech"))

        let pcm = Data(repeating: 0x2A, count: 32_000) // 1s of 16 kHz PCM16 <= 480 KB
        var sentPrompts: [String] = []
        var captured = false

        let manager = SessionVoiceManager(
            chatId: "chat-1",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: { captured = true },
            stopRemoteCapture: { pcm },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { prompt in
            sentPrompts.append(prompt)
        }
        XCTAssertTrue(captured)
        XCTAssertEqual(manager.phase, .listening(transcript: ""))

        await manager.finishRemoteTake()

        XCTAssertTrue(transport.stagedChunks.isEmpty)
        XCTAssertEqual(transport.transcribeCalls.count, 1)
        XCTAssertEqual(transport.transcribeCalls.first?.format, "pcm_s16le")
        XCTAssertEqual(transport.transcribeCalls.first?.sampleRate, 16_000)
        XCTAssertEqual(transport.transcribeCalls.first?.audioBase64, pcm.base64EncodedString())
        XCTAssertEqual(sentPrompts, ["Run all unit tests"])
        XCTAssertEqual(manager.phase, .processing(prompt: "Run all unit tests"))
    }

    func testChunkedTranscriptionStagesBeforeTranscribing() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        transport.transcribeReply = .success(TranscribeAudioReply(text: "Long chunked take", verdict: "speech"))

        let bigPcm = Data(repeating: 0x11, count: 1_000_000) // > 480 KB -> 3 chunks
        var sentPrompts: [String] = []

        let manager = SessionVoiceManager(
            chatId: "chat-1",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { bigPcm },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { sentPrompts.append($0) }
        await manager.finishRemoteTake()

        XCTAssertEqual(transport.stagedChunks.count, 3)
        XCTAssertEqual(transport.stagedChunks.map(\.seq), [0, 1, 2])
        XCTAssertEqual(transport.transcribeCalls.count, 1)
        XCTAssertNotNil(transport.transcribeCalls.first?.takeId)
        XCTAssertNil(transport.transcribeCalls.first?.audioBase64)
        XCTAssertEqual(sentPrompts, ["Long chunked take"])
    }

    func testSilentTranscriptShowsNoticeAndResumesListening() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        transport.transcribeReply = .success(TranscribeAudioReply(text: "   ", verdict: "silent"))

        var sentPrompts: [String] = []
        var captureStarts = 0

        let manager = SessionVoiceManager(
            chatId: "chat-1",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: { captureStarts += 1 },
            stopRemoteCapture: { Data(repeating: 0, count: 6400) },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { sentPrompts.append($0) }
        await manager.finishRemoteTake()

        XCTAssertTrue(sentPrompts.isEmpty)
        XCTAssertEqual(manager.notice, "Didn't catch anything.")
        XCTAssertEqual(manager.phase, .listening(transcript: ""))
        XCTAssertEqual(captureStarts, 2)
    }

    func testExplicitSwitchToAppleSpeechLeavesParakeetCleanly() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: false, phase: "idle"))]
        var savedRaw: String?
        var appleSpeechStarted = false

        let manager = SessionVoiceManager(
            chatId: "chat-1",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            saveProviderRaw: { savedRaw = $0 },
            requestMicPermission: { true },
            startAppleSpeech: { appleSpeechStarted = true },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { _ in }
        XCTAssertFalse(appleSpeechStarted)

        await manager.switchProvider(.appleSpeech)
        XCTAssertEqual(manager.provider, .appleSpeech)
        XCTAssertEqual(savedRaw, "apple")
        XCTAssertTrue(appleSpeechStarted)
    }

    func testOfflineUnsupportedAndOlderMacSurfaceClearError() async {
        // 1. Offline Mac
        let offlineMgr = SessionVoiceManager(
            chatId: "chat-1",
            transport: MockDesktopDictationTransport(),
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { _ in false },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            sleep: { _ in }
        )
        await offlineMgr.start(entries: [], runLive: false) { _ in }
        if case .error(let msg) = offlineMgr.phase {
            XCTAssertTrue(msg.contains("Studio Mac"), msg)
        } else {
            XCTFail("expected offline error, got \(offlineMgr.phase)")
        }

        // 2. Unsupported Mac (Intel / missing worker)
        let unsupportedTransport = MockDesktopDictationTransport()
        unsupportedTransport.statusQueue = [
            .success(makeStatus(platformSupported: false, workerAvailable: false, installed: false, phase: "idle"))
        ]
        let unsupportedMgr = SessionVoiceManager(
            chatId: "chat-1",
            transport: unsupportedTransport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { _ in true },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            sleep: { _ in }
        )
        await unsupportedMgr.start(entries: [], runLive: false) { _ in }
        if case .error(let msg) = unsupportedMgr.phase {
            XCTAssertTrue(msg.contains("Apple Silicon") || msg.contains("Studio Mac"), msg)
        } else {
            XCTFail("expected unsupported error, got \(unsupportedMgr.phase)")
        }

        // 3. Older Mac returning unknown method
        let olderTransport = MockDesktopDictationTransport()
        olderTransport.statusQueue = [.failure(RelayError.rpc("unknown method GetDictationStatus"))]
        let olderMgr = SessionVoiceManager(
            chatId: "chat-1",
            transport: olderTransport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { _ in true },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            sleep: { _ in }
        )
        await olderMgr.start(entries: [], runLive: false) { _ in }
        if case .error(let msg) = olderMgr.phase {
            XCTAssertTrue(msg.contains("Update CodeGraff") && msg.contains("Studio Mac"), msg)
        } else {
            XCTFail("expected update error, got \(olderMgr.phase)")
        }
    }

    func testChunkBoundaryExact480KBUsesSingleShotAnd480002UsesChunked() async {
        // Pure chunk splitter bounds (kills M16b).
        XCTAssertTrue(VoiceCaptureRules.chunks(for: Data()).isEmpty)
        let exactChunks = VoiceCaptureRules.chunks(for: Data(repeating: 0x05, count: VoiceCaptureRules.maxChunkBytes))
        XCTAssertEqual(exactChunks.map(\.count), [480_000])
        let splitChunks = VoiceCaptureRules.chunks(for: Data(repeating: 0x05, count: VoiceCaptureRules.maxChunkBytes + 2))
        XCTAssertEqual(splitChunks.map(\.count), [480_000, 2])

        // Single-shot vs chunked threshold at 480,000 bytes (kills M16a).
        let exactTransport = MockDesktopDictationTransport()
        exactTransport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        exactTransport.transcribeReply = .success(TranscribeAudioReply(text: "exact edge", verdict: "speech"))
        let exactMgr = SessionVoiceManager(
            chatId: "chat-exact",
            transport: exactTransport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { Data(repeating: 0x22, count: VoiceCaptureRules.maxChunkBytes) },
            sleep: { _ in }
        )
        await exactMgr.start(entries: [], runLive: false) { _ in }
        await exactMgr.finishRemoteTake()
        XCTAssertTrue(exactTransport.stagedChunks.isEmpty, "480,000 bytes must stay single-shot")
        XCTAssertEqual(exactTransport.transcribeCalls.count, 1)
        XCTAssertNil(exactTransport.transcribeCalls.first?.takeId)
        XCTAssertNotNil(exactTransport.transcribeCalls.first?.audioBase64)

        // 480,002 bytes must switch to staged chunking with exact [480,000, 2] chunks.
        let chunkedTransport = MockDesktopDictationTransport()
        chunkedTransport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        chunkedTransport.transcribeReply = .success(TranscribeAudioReply(text: "split edge", verdict: "speech"))
        let chunkedMgr = SessionVoiceManager(
            chatId: "chat-chunked",
            transport: chunkedTransport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { Data(repeating: 0x22, count: VoiceCaptureRules.maxChunkBytes + 2) },
            sleep: { _ in }
        )
        await chunkedMgr.start(entries: [], runLive: false) { _ in }
        await chunkedMgr.finishRemoteTake()
        let decodedSizes = chunkedTransport.stagedChunks.map { Data(base64Encoded: $0.audioBase64)?.count ?? -1 }
        XCTAssertEqual(decodedSizes, [480_000, 2])
        XCTAssertNotNil(chunkedTransport.transcribeCalls.first?.takeId)
        XCTAssertNil(chunkedTransport.transcribeCalls.first?.audioBase64)
    }

    func testCaptureEdgeInputsOddEmptyOversizedUnicodeWhitespaceAndSilentRule() async {
        // 1. VoiceCaptureRules.isSilent rules.
        XCTAssertTrue(VoiceCaptureRules.isSilent(pcm16Data: Data(count: 6_398)))
        XCTAssertTrue(VoiceCaptureRules.isSilent(pcm16Data: Data(count: 6_400)))
        var loudPcm = Data(count: 6_400)
        for i in 0..<3_200 {
            let sample: Int16 = (i % 2 == 0) ? 10_000 : -10_000
            loudPcm[i * 2] = UInt8(truncatingIfNeeded: sample)
            loudPcm[i * 2 + 1] = UInt8(truncatingIfNeeded: sample >> 8)
        }
        XCTAssertFalse(VoiceCaptureRules.isSilent(pcm16Data: loudPcm))

        // 2. Empty 0-byte capture produces notice without RPC or prompt send.
        var capturedBuffer = Data()
        var sentPrompts: [String] = []
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        let manager = SessionVoiceManager(
            chatId: "chat-edge",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { capturedBuffer },
            sleep: { _ in }
        )
        await manager.start(entries: [], runLive: false) { sentPrompts.append($0) }
        await manager.finishRemoteTake()
        XCTAssertTrue(transport.transcribeCalls.isEmpty)
        XCTAssertTrue(sentPrompts.isEmpty)
        XCTAssertEqual(manager.notice, "Didn't catch anything.")

        // 3. Odd-byte PCM16 (32,001 bytes) trims to even 32,000 bytes and sends Unicode/RTL text.
        capturedBuffer = Data(repeating: 0x2A, count: 32_001)
        transport.transcribeReply = .success(TranscribeAudioReply(text: "café 🚀 مرحبا", verdict: "speech"))
        await manager.finishRemoteTake()
        let sentData = Data(base64Encoded: transport.transcribeCalls.last?.audioBase64 ?? "")
        XCTAssertEqual(sentData?.count, 32_000)
        XCTAssertEqual(sentPrompts, ["café 🚀 مرحبا"])

        // 4. Whitespace-only reply with verdict="speech" must never send an empty prompt.
        transport.transcribeReply = .success(TranscribeAudioReply(text: "  \n\t ", verdict: "speech"))
        await manager.finishRemoteTake()
        XCTAssertEqual(sentPrompts, ["café 🚀 مرحبا"])
        XCTAssertEqual(manager.notice, "Didn't catch anything.")
        XCTAssertEqual(manager.phase, .listening(transcript: ""))

        // 5. Oversized buffer (> 3,840,000 bytes) caps at 3,840,000 bytes across 8 chunks.
        capturedBuffer = Data(repeating: 0x11, count: VoiceCaptureRules.maxAudioBytes + 10_000)
        transport.stagedChunks.removeAll()
        transport.transcribeReply = .success(TranscribeAudioReply(text: "capped", verdict: "speech"))
        await manager.finishRemoteTake()
        let totalStaged = transport.stagedChunks.reduce(0) { $0 + (Data(base64Encoded: $1.audioBase64)?.count ?? 0) }
        XCTAssertEqual(totalStaged, VoiceCaptureRules.maxAudioBytes)
        XCTAssertEqual(transport.stagedChunks.count, 8)
    }

    func testTranscribeRpcErrorsAndConcurrentFinishGuard() async {
        // 1. Legacy Mac returning unknown method on TranscribeAudio surfaces Update CodeGraff error.
        let legacyTransport = MockDesktopDictationTransport()
        legacyTransport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        legacyTransport.transcribeReply = .failure(RelayError.rpc("unknown method TranscribeAudio"))
        let legacyMgr = SessionVoiceManager(
            chatId: "chat-legacy",
            transport: legacyTransport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { Data(repeating: 0x2A, count: 16_000) },
            sleep: { _ in }
        )
        await legacyMgr.start(entries: [], runLive: false) { _ in }
        await legacyMgr.finishRemoteTake()
        if case .error(let msg) = legacyMgr.phase {
            XCTAssertTrue(msg.contains("Update CodeGraff") && msg.contains("Studio Mac"), msg)
        } else {
            XCTFail("expected update error, got \(legacyMgr.phase)")
        }

        // 2. Concurrent double-tap on finishRemoteTake sends only one transcribeAudio RPC.
        let gatedTransport = MockDesktopDictationTransport()
        gatedTransport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        var transcribeContinuations: [CheckedContinuation<TranscribeAudioReply, Error>] = []
        gatedTransport.onTranscribeAudio = { _, _, _, _, _ in
            try await withCheckedThrowingContinuation { cont in
                transcribeContinuations.append(cont)
            }
        }
        let mgr = SessionVoiceManager(
            chatId: "chat-double-finish",
            transport: gatedTransport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { Data(repeating: 0x2A, count: 16_000) },
            sleep: { _ in }
        )
        await mgr.start(entries: [], runLive: false) { _ in }
        let first = Task { @MainActor in await mgr.finishRemoteTake() }
        while transcribeContinuations.isEmpty { await Task.yield() }
        let second = Task { @MainActor in await mgr.finishRemoteTake() }
        await Task.yield()
        XCTAssertEqual(gatedTransport.transcribeCalls.count, 1)
        for cont in transcribeContinuations {
            cont.resume(returning: TranscribeAudioReply(text: "once", verdict: "speech"))
        }
        await first.value
        await second.value
        XCTAssertEqual(gatedTransport.transcribeCalls.count, 1)
    }

    func testRapidDoubleTapDownloadModelOnHostSendsOnlyOneRpc() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: false, phase: "idle"))]
        var downloadContinuations: [CheckedContinuation<HostDictationStatus, Error>] = []
        transport.onDownloadModel = { _ in
            try await withCheckedThrowingContinuation { cont in
                downloadContinuations.append(cont)
            }
        }

        let manager = SessionVoiceManager(
            chatId: "chat-double-dl",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            sleep: { _ in }
        )
        await manager.start(entries: [], runLive: false) { _ in }

        let tap1 = Task { @MainActor in await manager.downloadModelOnHost() }
        while downloadContinuations.isEmpty { await Task.yield() }
        let tap2 = Task { @MainActor in await manager.downloadModelOnHost() }
        await Task.yield()

        for cont in downloadContinuations {
            cont.resume(returning: makeStatus(installed: true, phase: "installed"))
        }
        await tap1.value
        await tap2.value

        XCTAssertEqual(transport.downloadCalls.count, 1, "rapid double-tap on Download must not send duplicate DownloadDictationModel RPCs")
    }

    func testSwitchProviderMidTranscribeIgnoresStaleReply() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        var transcribeContinuations: [CheckedContinuation<TranscribeAudioReply, Error>] = []
        transport.onTranscribeAudio = { _, _, _, _, _ in
            try await withCheckedThrowingContinuation { cont in
                transcribeContinuations.append(cont)
            }
        }
        var sentPrompts: [String] = []

        let manager = SessionVoiceManager(
            chatId: "chat-switch-mid-tx",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            saveProviderRaw: { _ in },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { Data(repeating: 0x2A, count: 16_000) },
            startAppleSpeech: {},
            sleep: { _ in }
        )
        await manager.start(entries: [], runLive: false) { sentPrompts.append($0) }

        let finishTask = Task { @MainActor in await manager.finishRemoteTake() }
        while transcribeContinuations.isEmpty { await Task.yield() }
        XCTAssertEqual(manager.phase, .transcribing)

        await manager.switchProvider(.appleSpeech)
        XCTAssertEqual(manager.provider, .appleSpeech)
        XCTAssertEqual(manager.phase, .listening(transcript: ""))

        // Stale remote transcription completes after switching to Apple Speech.
        for cont in transcribeContinuations {
            cont.resume(returning: TranscribeAudioReply(text: "stale mac words", verdict: "speech"))
        }
        await finishTask.value

        XCTAssertTrue(sentPrompts.isEmpty, "stale remote transcription must not send a prompt after switching to Apple Speech")
        XCTAssertEqual(manager.phase, .listening(transcript: ""))
    }

    func testStopMidTranscribeIgnoresStaleReply() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: true, phase: "installed"))]
        var transcribeContinuations: [CheckedContinuation<TranscribeAudioReply, Error>] = []
        transport.onTranscribeAudio = { _, _, _, _, _ in
            try await withCheckedThrowingContinuation { cont in
                transcribeContinuations.append(cont)
            }
        }
        var sentPrompts: [String] = []

        let manager = SessionVoiceManager(
            chatId: "chat-stop-mid-tx",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { Data(repeating: 0x2A, count: 16_000) },
            sleep: { _ in }
        )
        await manager.start(entries: [], runLive: false) { sentPrompts.append($0) }

        let finishTask = Task { @MainActor in await manager.finishRemoteTake() }
        while transcribeContinuations.isEmpty { await Task.yield() }
        XCTAssertEqual(manager.phase, .transcribing)

        manager.stop()
        XCTAssertEqual(manager.phase, .idle)

        for cont in transcribeContinuations {
            cont.resume(returning: TranscribeAudioReply(text: "after stop", verdict: "speech"))
        }
        await finishTask.value

        XCTAssertTrue(sentPrompts.isEmpty, "stale transcription must not fire after stop()")
        XCTAssertEqual(manager.phase, .idle)
    }

    func testSwitchProviderWhileCheckingStatusIgnoresStaleStatus() async {
        let transport = MockDesktopDictationTransport()
        var statusContinuations: [CheckedContinuation<HostDictationStatus, Error>] = []
        transport.onDictationStatus = { _ in
            try await withCheckedThrowingContinuation { cont in
                statusContinuations.append(cont)
            }
        }

        let manager = SessionVoiceManager(
            chatId: "chat-switch-mid-status",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            saveProviderRaw: { _ in },
            requestMicPermission: { true },
            startRemoteCapture: {},
            startAppleSpeech: {},
            sleep: { _ in }
        )

        let startTask = Task { @MainActor in await manager.start(entries: [], runLive: false) { _ in } }
        while statusContinuations.isEmpty { await Task.yield() }

        await manager.switchProvider(.appleSpeech)
        XCTAssertEqual(manager.provider, .appleSpeech)
        XCTAssertEqual(manager.phase, .listening(transcript: ""))

        for cont in statusContinuations {
            cont.resume(returning: makeStatus(installed: false, phase: "idle"))
        }
        await startTask.value

        XCTAssertEqual(manager.phase, .listening(transcript: ""), "stale dictationStatus reply must not clobber Apple Speech phase")
    }

    func testSwitchProviderMidDownloadStopsPolling() async {
        let transport = MockDesktopDictationTransport()
        transport.statusQueue = [.success(makeStatus(installed: false, phase: "idle"))]
        transport.downloadReply = .success(makeStatus(installed: false, phase: "downloading", partBytes: 50_000_000))
        var pollCount = 0
        var secondPollReady = false
        var mgrRef: SessionVoiceManager?
        transport.onDictationStatus = { _ in
            if pollCount == 0 {
                pollCount += 1
                return HostDictationStatus(
                    platformSupported: true,
                    workerAvailable: true,
                    modelId: "parakeet-unified-en-0.6b",
                    title: "NVIDIA Parakeet Unified English 0.6B",
                    installed: false,
                    phase: "idle",
                    partBytes: 0,
                    totalBytes: 731_357_568,
                    convertedBytes: 765_278_974,
                    failure: nil
                )
            }
            pollCount += 1
            if !secondPollReady {
                secondPollReady = true
                await mgrRef?.switchProvider(.appleSpeech)
            }
            return HostDictationStatus(
                platformSupported: true,
                workerAvailable: true,
                modelId: "parakeet-unified-en-0.6b",
                title: "NVIDIA Parakeet Unified English 0.6B",
                installed: false,
                phase: "downloading",
                partBytes: 100_000_000,
                totalBytes: 731_357_568,
                convertedBytes: 765_278_974,
                failure: nil
            )
        }

        let manager = SessionVoiceManager(
            chatId: "chat-switch-mid-poll",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "parakeet" },
            saveProviderRaw: { _ in },
            requestMicPermission: { true },
            startRemoteCapture: {},
            startAppleSpeech: {},
            sleep: { _ in }
        )
        mgrRef = manager

        await manager.start(entries: [], runLive: false) { _ in }
        await manager.downloadModelOnHost()

        XCTAssertEqual(manager.provider, .appleSpeech)
        XCTAssertEqual(manager.phase, .listening(transcript: ""))
        XCTAssertEqual(pollCount, 2, "polling must stop immediately after switching to Apple Speech")
    }

    func testRemoteSilenceAutoSendRuleRequiresHeardSpeechAndThreshold() {
        XCTAssertFalse(VoiceCaptureRules.shouldAutoSendRemote(heardSpeech: false, silenceElapsedMs: 2_000))
        XCTAssertFalse(VoiceCaptureRules.shouldAutoSendRemote(heardSpeech: true, silenceElapsedMs: 1_399))
        XCTAssertTrue(VoiceCaptureRules.shouldAutoSendRemote(heardSpeech: true, silenceElapsedMs: 1_400))
        XCTAssertTrue(VoiceCaptureRules.shouldAutoSendRemote(heardSpeech: true, silenceElapsedMs: 2_500))
    }

    func testCohereProviderForwardsCohereModelIdOnStatusDownloadCancelAndTranscribe() async {
        let transport = MockDesktopDictationTransport()
        let cohereIdle = HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: VoiceTranscriptionRules.cohereModelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: false,
            phase: "idle",
            partBytes: 0,
            totalBytes: 472_493_568,
            convertedBytes: 472_661_154,
            failure: nil
        )
        let cohereDownloading = HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: VoiceTranscriptionRules.cohereModelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: false,
            phase: "downloading",
            partBytes: 200_000_000,
            totalBytes: 472_493_568,
            convertedBytes: 472_661_154,
            failure: nil
        )
        let cohereInstalled = HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: VoiceTranscriptionRules.cohereModelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: true,
            phase: "installed",
            partBytes: 0,
            totalBytes: 472_493_568,
            convertedBytes: 472_661_154,
            failure: nil
        )
        transport.statusQueue = [
            .success(cohereIdle),
            .success(cohereInstalled),
        ]
        transport.downloadReply = .success(cohereDownloading)
        transport.transcribeReply = .success(TranscribeAudioReply(text: "Bonjour tout le monde", verdict: "speech"))

        let pcm = Data(repeating: 0x2A, count: 32_000)
        var sentPrompts: [String] = []
        let manager = SessionVoiceManager(
            chatId: "chat-cohere",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "cohere" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { pcm },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { sentPrompts.append($0) }
        XCTAssertEqual(manager.provider, .desktopCohere)
        XCTAssertEqual(manager.phase, .needsDownload(hostId: "mac-2", hostName: "Studio Mac", totalBytes: 472_493_568))
        XCTAssertEqual(transport.statusModelIds, [VoiceTranscriptionRules.cohereModelId])

        await manager.downloadModelOnHost()
        XCTAssertEqual(transport.downloadModelIds, [VoiceTranscriptionRules.cohereModelId])
        XCTAssertEqual(manager.phase, .listening(transcript: ""))

        await manager.finishRemoteTake()
        XCTAssertEqual(transport.transcribeModelIds, [VoiceTranscriptionRules.cohereModelId])
        XCTAssertEqual(sentPrompts, ["Bonjour tout le monde"])
    }

    func testCohere2BProviderForwardsCohere2BModelIdOnStatusDownloadCancelAndTranscribe() async {
        let transport = MockDesktopDictationTransport()
        let cohere2BIdle = HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: VoiceTranscriptionRules.cohere2BModelId,
            title: VoiceTranscriptionRules.cohere2BModelTitle,
            installed: false,
            phase: "idle",
            partBytes: 0,
            totalBytes: 2_398_041_920,
            convertedBytes: 2_398_209_519,
            failure: nil
        )
        let cohere2BDownloading = HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: VoiceTranscriptionRules.cohere2BModelId,
            title: VoiceTranscriptionRules.cohere2BModelTitle,
            installed: false,
            phase: "downloading",
            partBytes: 400_000_000,
            totalBytes: 2_398_041_920,
            convertedBytes: 2_398_209_519,
            failure: nil
        )
        let cohere2BInstalled = HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: VoiceTranscriptionRules.cohere2BModelId,
            title: VoiceTranscriptionRules.cohere2BModelTitle,
            installed: true,
            phase: "installed",
            partBytes: 0,
            totalBytes: 2_398_041_920,
            convertedBytes: 2_398_209_519,
            failure: nil
        )
        transport.statusQueue = [
            .success(cohere2BIdle),
            .success(cohere2BInstalled),
        ]
        transport.downloadReply = .success(cohere2BDownloading)
        transport.transcribeReply = .success(TranscribeAudioReply(text: "Guten Tag allerseits", verdict: "speech"))

        let pcm = Data(repeating: 0x2A, count: 32_000)
        var sentPrompts: [String] = []
        let manager = SessionVoiceManager(
            chatId: "chat-cohere-2b",
            transport: transport,
            chatHostId: mac2.id,
            devices: [mac2],
            deviceOnline: { $0 == "mac-2" },
            loadProviderRaw: { "cohere-2b" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { pcm },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { sentPrompts.append($0) }
        XCTAssertEqual(manager.provider, .desktopCohere2B)
        XCTAssertEqual(manager.phase, .needsDownload(hostId: "mac-2", hostName: "Studio Mac", totalBytes: 2_398_041_920))
        XCTAssertEqual(transport.statusModelIds, [VoiceTranscriptionRules.cohere2BModelId])

        await manager.downloadModelOnHost()
        XCTAssertEqual(transport.downloadModelIds, [VoiceTranscriptionRules.cohere2BModelId])
        XCTAssertEqual(manager.phase, .listening(transcript: ""))

        await manager.finishRemoteTake()
        XCTAssertEqual(transport.transcribeModelIds, [VoiceTranscriptionRules.cohere2BModelId])
        XCTAssertEqual(sentPrompts, ["Guten Tag allerseits"])
    }

    func testOnDeviceCohereRuntimeLinksVersion() {
        XCTAssertEqual(OnDeviceCohereRuntime.libraryVersion, "0.3.82")
        let cap = OnDeviceMetalCapability.current()
        let wssMiB = cap.recommendedWorkingSetBytes / (1024 * 1024)
        let availMiB = cap.availableMemoryBytes / (1024 * 1024)
        print("METAL_CAPABILITY device=\(cap.deviceName) workingSetMiB=\(wssMiB) availMemMiB=\(availMiB) metal4=\(cap.supportsMetal4) apple10=\(cap.supportsApple10) summary=\(cap.summaryLabel)")
        XCTAssertFalse(cap.deviceName.isEmpty)
        XCTAssertFalse(cap.summaryLabel.isEmpty)
    }

    func testOnDeviceCohereStoreCatalogMarkerAndStagingTransitions() throws {
        let nano = try XCTUnwrap(OnDeviceCohereModelSpec.forId(VoiceTranscriptionRules.cohereModelId))
        XCTAssertEqual(nano.weights.sha256, "32f9d8a6f586f5972cc31357ef2125c3f9e48d97b935bd5c834154883da48c62")
        XCTAssertEqual(nano.weights.bytes, 472_493_568)
        XCTAssertEqual(nano.config.bytes, 154_797)
        XCTAssertEqual(nano.engineTag, "nanoattention-cohere-1")

        let b2 = try XCTUnwrap(OnDeviceCohereModelSpec.forId(VoiceTranscriptionRules.cohere2BModelId))
        XCTAssertEqual(b2.weights.sha256, "a63681352815930f00908af476b94e99c1813e0f9067be6f131626bc30c364f9")
        XCTAssertEqual(b2.weights.bytes, 2_398_041_920)
        XCTAssertEqual(b2.config.bytes, 154_794)
        XCTAssertEqual(b2.engineTag, "nanoattention-cohere-2")

        let validMarker = "sha256 \(nano.weights.sha256)\nweights \(nano.weights.bytes)\nconfig \(nano.config.bytes)\nengine \(nano.engineTag)\n"
        XCTAssertTrue(OnDeviceCohereStore.verifyMarkerText(validMarker, weightsBytes: nano.weights.bytes, configBytes: nano.config.bytes, spec: nano))
        XCTAssertFalse(OnDeviceCohereStore.verifyMarkerText(validMarker + "extra 1\n", weightsBytes: nano.weights.bytes, configBytes: nano.config.bytes, spec: nano))
        XCTAssertFalse(OnDeviceCohereStore.verifyMarkerText(validMarker, weightsBytes: nano.weights.bytes + 1, configBytes: nano.config.bytes, spec: nano))

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("cohere-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let store = OnDeviceCohereStore(baseDirectory: tempRoot)
        let idle = store.status(modelId: nano.id)
        XCTAssertFalse(idle.installed)
        XCTAssertEqual(idle.phase, "idle")
        XCTAssertEqual(idle.partBytes, 0)
        XCTAssertEqual(idle.totalBytes, nano.totalBytes)

        let stagingDir = store.stagingDirectory(for: nano.id)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try Data(repeating: 0xAA, count: 4096).write(to: stagingDir.appendingPathComponent("model.safetensors.part"))

        let paused = store.status(modelId: nano.id)
        XCTAssertFalse(paused.installed)
        XCTAssertEqual(paused.phase, "paused")
        XCTAssertEqual(paused.partBytes, 4096)
    }

    func testOnDeviceCohereManagerLifecycleWithoutMacHost() async {
        let engine = MockOnDeviceDictationEngine()
        let nanoTotal = OnDeviceCohereModelSpec.cohereNano.totalBytes
        let idle = HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: VoiceTranscriptionRules.cohereModelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: false,
            phase: "idle",
            partBytes: 0,
            totalBytes: nanoTotal,
            convertedBytes: nanoTotal,
            failure: nil
        )
        let downloading = HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: VoiceTranscriptionRules.cohereModelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: false,
            phase: "downloading",
            partBytes: 150_000_000,
            totalBytes: nanoTotal,
            convertedBytes: nanoTotal,
            failure: nil
        )
        let installed = HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: VoiceTranscriptionRules.cohereModelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: true,
            phase: "installed",
            partBytes: nanoTotal,
            totalBytes: nanoTotal,
            convertedBytes: nanoTotal,
            failure: nil
        )
        engine.statusQueue = [idle, downloading, installed]
        engine.downloadReply = .success(downloading)

        let pcm = Data(repeating: 0x2A, count: 32_000)
        var sentPrompts: [String] = []
        let manager = SessionVoiceManager(
            chatId: "chat-cohere-local",
            transport: nil,
            onDeviceEngine: engine,
            chatHostId: nil,
            devices: [],
            deviceOnline: { _ in false },
            loadProviderRaw: { "cohere-local" },
            requestMicPermission: { true },
            startRemoteCapture: {},
            stopRemoteCapture: { pcm },
            sleep: { _ in }
        )

        await manager.start(entries: [], runLive: false) { sentPrompts.append($0) }
        XCTAssertEqual(manager.provider, .localCohere)
        XCTAssertEqual(
            manager.phase,
            .needsDownload(
                hostId: SessionVoiceManager.localDeviceHostId,
                hostName: SessionVoiceManager.localDeviceHostName,
                totalBytes: nanoTotal
            )
        )
        XCTAssertEqual(engine.statusModelIds, [VoiceTranscriptionRules.cohereModelId])

        await manager.downloadModelOnHost()
        XCTAssertEqual(engine.downloadModelIds, [VoiceTranscriptionRules.cohereModelId])
        XCTAssertEqual(manager.phase, .listening(transcript: ""))

        await manager.finishRemoteTake()
        XCTAssertEqual(engine.transcribeModelIds, [VoiceTranscriptionRules.cohereModelId])
        XCTAssertEqual(manager.activeBackendSummary, "Metal 4 + MPP")
        XCTAssertEqual(sentPrompts, ["local metal 4 transcript"])

        await manager.switchProvider(.localCohere2B)
        XCTAssertEqual(manager.provider, .localCohere2B)
        XCTAssertNil(manager.activeBackendSummary)
        XCTAssertEqual(engine.statusModelIds.last, VoiceTranscriptionRules.cohere2BModelId)
    }

    func testOnDeviceCohereLiveMetal4SmokeIfTriggered() async throws {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw XCTSkip("Documents directory unavailable")
        }
        let triggerURL = docs.appendingPathComponent("harness_live_cohere_test.pcm16")
        guard fm.fileExists(atPath: triggerURL.path) else {
            throw XCTSkip("Live device clip not staged")
        }
        defer { try? fm.removeItem(at: triggerURL) }

        let pcmData = try Data(contentsOf: triggerURL)
        XCTAssertGreaterThanOrEqual(pcmData.count, VoiceCaptureRules.minTakeSamples * 2)

        let manager = OnDeviceCohereManager.shared
        let modelId = VoiceTranscriptionRules.cohereModelId
        var status = manager.dictationStatus(modelId: modelId)
        XCTAssertTrue(status.platformSupported, "Metal GPU must be supported")

        if !status.installed {
            status = try await manager.downloadDictationModel(modelId: modelId)
            let deadline = Date().addingTimeInterval(180)
            while !status.installed && status.failure == nil && Date() < deadline {
                try await Task.sleep(nanoseconds: 500_000_000)
                status = manager.dictationStatus(modelId: modelId)
            }
        }
        XCTAssertNil(status.failure)
        XCTAssertTrue(status.installed, "Cohere Nano must finish installing before live transcribe")

        let cold = try await manager.transcribeAudio(pcm16Data: pcmData, modelId: modelId)
        let warm = try await manager.transcribeAudio(pcm16Data: pcmData, modelId: modelId)
        let cap = OnDeviceMetalCapability.current()
        let wssMiB = cap.recommendedWorkingSetBytes / (1024 * 1024)
        let availMiB = cap.availableMemoryBytes / (1024 * 1024)
        print("LIVE_COHERE_METAL4 device=\(warm.deviceName) backend=\(warm.backendName) workingSetMiB=\(wssMiB) availMemMiB=\(availMiB) coldMs=\(cold.elapsedMs) warmMs=\(warm.elapsedMs) coldText=\"\(cold.text)\" warmText=\"\(warm.text)\"")

        XCTAssertEqual(cold.verdict, "speech")
        XCTAssertEqual(warm.verdict, "speech")
        XCTAssertFalse(cold.text.isEmpty)
        XCTAssertFalse(warm.text.isEmpty)
        XCTAssertFalse(warm.backendName.isEmpty)

        await manager.runtime.unload()

        let b2Id = VoiceTranscriptionRules.cohere2BModelId
        if manager.dictationStatus(modelId: b2Id).installed {
            let capBefore2B = OnDeviceMetalCapability.current()
            let availBefore2BMiB = capBefore2B.availableMemoryBytes / (1024 * 1024)
            print("LIVE_COHERE_2B_PREFLIGHT availMemMiB=\(availBefore2BMiB)")
            let cold2b = try await manager.transcribeAudio(pcm16Data: pcmData, modelId: b2Id)
            let warm2b = try await manager.transcribeAudio(pcm16Data: pcmData, modelId: b2Id)
            let availAfter2BMiB = OnDeviceMetalCapability.current().availableMemoryBytes / (1024 * 1024)
            print("LIVE_COHERE_2B_METAL4 device=\(warm2b.deviceName) backend=\(warm2b.backendName) workingSetMiB=\(wssMiB) availMemAfterMiB=\(availAfter2BMiB) coldMs=\(cold2b.elapsedMs) warmMs=\(warm2b.elapsedMs) coldText=\"\(cold2b.text)\" warmText=\"\(warm2b.text)\"")
            XCTAssertEqual(cold2b.verdict, "speech")
            XCTAssertEqual(warm2b.verdict, "speech")
            XCTAssertFalse(cold2b.text.isEmpty)
            XCTAssertFalse(warm2b.text.isEmpty)
            await manager.runtime.unload()

            // Verify switching back from 2B to Nano and repeated unloads stay crash-free.
            let reloadNano = try await manager.transcribeAudio(pcm16Data: pcmData, modelId: modelId)
            XCTAssertEqual(reloadNano.verdict, "speech")
            XCTAssertFalse(reloadNano.text.isEmpty)
            await manager.runtime.unload()
            await manager.runtime.unload()
        }
    }
}
