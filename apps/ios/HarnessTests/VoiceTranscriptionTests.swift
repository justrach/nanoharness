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
    var stagedChunks: [(deviceId: String, takeId: String, seq: Int, audioBase64: String)] = []
    var transcribeCalls: [(deviceId: String, takeId: String?, audioBase64: String?, format: String, sampleRate: Int)] = []

    func dictationStatus(deviceId: String) async throws -> HostDictationStatus {
        statusCalls.append(deviceId)
        if !statusQueue.isEmpty {
            return try statusQueue.removeFirst().get()
        }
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

    func downloadDictationModel(deviceId: String) async throws -> HostDictationStatus {
        downloadCalls.append(deviceId)
        if let downloadReply { return try downloadReply.get() }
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

    func cancelDictationDownload(deviceId: String) async throws -> HostDictationStatus {
        cancelCalls.append(deviceId)
        if let cancelReply { return try cancelReply.get() }
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: "parakeet-unified-en-0.6b",
            title: "NVIDIA Parakeet Unified English 0.6B",
            installed: false,
            phase: "paused",
            partBytes: 100_000_000,
            totalBytes: 731_357_568,
            convertedBytes: 765_278_974,
            failure: nil
        )
    }

    func removeDictationModel(deviceId: String) async throws -> HostDictationStatus {
        if let removeReply { return try removeReply.get() }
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

    func stageAudioChunk(deviceId: String, takeId: String, seq: Int, audioBase64: String) async throws {
        stagedChunks.append((deviceId, takeId, seq, audioBase64))
    }

    func transcribeAudio(
        deviceId: String,
        takeId: String?,
        audioBase64: String?,
        format: String,
        sampleRate: Int
    ) async throws -> TranscribeAudioReply {
        transcribeCalls.append((deviceId, takeId, audioBase64, format, sampleRate))
        return try transcribeReply.get()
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

    func testDefaultProviderIsDesktopParakeetAndSavedAppleOverrides() {
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: nil), .desktopParakeet)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: ""), .desktopParakeet)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: "parakeet"), .desktopParakeet)
        XCTAssertEqual(VoiceTranscriptionRules.resolveProvider(storedRaw: "apple"), .appleSpeech)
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
            loadProviderRaw: { nil },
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
            loadProviderRaw: { nil },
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
            loadProviderRaw: { nil },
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
            loadProviderRaw: { nil },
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
            loadProviderRaw: { nil },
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
            loadProviderRaw: { nil },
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
            loadProviderRaw: { nil },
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
            loadProviderRaw: { nil },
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
            loadProviderRaw: { nil },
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
            loadProviderRaw: { nil },
            requestMicPermission: { true },
            sleep: { _ in }
        )
        await olderMgr.start(entries: [], runLive: false) { _ in }
        if case .error(let msg) = olderMgr.phase {
            XCTAssertTrue(msg.contains("Update Harness") && msg.contains("Studio Mac"), msg)
        } else {
            XCTFail("expected update error, got \(olderMgr.phase)")
        }
    }
}
