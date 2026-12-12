import XCTest
@testable import Harness

@MainActor
private final class InlineMockOnDeviceEngine: OnDeviceDictationEngine {
    var hardwareSummary = "Apple A20 Pro GPU · Metal 4 + MPP ready"
    var statusQueue: [HostDictationStatus] = []
    var downloadReply: Result<HostDictationStatus, Error>?
    var cancelReply: HostDictationStatus?
    var transcribeReplies: [Result<OnDeviceTranscriptionResult, Error>] = []
    var warmUpModelIds: [String] = []
    var transcribeAudioLengths: [Int] = []
    var unloadCount = 0

    func dictationStatus(modelId: String) -> HostDictationStatus {
        if !statusQueue.isEmpty {
            return statusQueue.removeFirst()
        }
        let total = OnDeviceCohereModelSpec.forId(modelId)?.totalBytes ?? 472_661_821
        return HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: true,
            phase: "installed",
            partBytes: total,
            totalBytes: total,
            convertedBytes: total,
            failure: nil
        )
    }

    func downloadDictationModel(modelId: String) async throws -> HostDictationStatus {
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
        dictationStatus(modelId: modelId)
    }

    func warmUp(modelId: String) async {
        warmUpModelIds.append(modelId)
    }

    func transcribeAudio(pcm16Data: Data, modelId: String) async throws -> OnDeviceTranscriptionResult {
        transcribeAudioLengths.append(pcm16Data.count)
        if !transcribeReplies.isEmpty {
            return try transcribeReplies.removeFirst().get()
        }
        return OnDeviceTranscriptionResult(
            text: "use the new token helper",
            verdict: "speech",
            backendName: "metal4+mpp",
            deviceName: "Apple A20 Pro GPU",
            elapsedMs: 34
        )
    }

    func unloadModel() {
        unloadCount += 1
    }
}

@MainActor
private final class InlineMockDesktopTransport: DesktopDictationTransport {
    var installed = true
    var transcribeReply: Result<TranscribeAudioReply, Error> = .success(
        TranscribeAudioReply(text: "mac parakeet reply", verdict: "speech")
    )
    var stagedCount = 0

    func dictationStatus(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        HostDictationStatus(
            platformSupported: true,
            workerAvailable: true,
            modelId: modelId ?? VoiceTranscriptionRules.modelId,
            title: VoiceTranscriptionRules.modelTitle,
            installed: installed,
            phase: installed ? "installed" : "idle",
            partBytes: 0,
            totalBytes: VoiceTranscriptionRules.modelBytes,
            convertedBytes: VoiceTranscriptionRules.convertedBytes,
            failure: nil
        )
    }

    func downloadDictationModel(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        try await dictationStatus(deviceId: deviceId, modelId: modelId)
    }

    func cancelDictationDownload(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        try await dictationStatus(deviceId: deviceId, modelId: modelId)
    }

    func removeDictationModel(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        try await dictationStatus(deviceId: deviceId, modelId: modelId)
    }

    func stageAudioChunk(deviceId: String, takeId: String, seq: Int, audioBase64: String) async throws {
        stagedCount += 1
    }

    func transcribeAudio(
        deviceId: String,
        takeId: String?,
        audioBase64: String?,
        format: String,
        sampleRate: Int,
        modelId: String?
    ) async throws -> TranscribeAudioReply {
        try transcribeReply.get()
    }
}

@MainActor
final class InlineDictationTests: XCTestCase {
    private static func makeSpeechLikePcm(bytes: Int) -> Data {
        var out = Data(count: bytes)
        out.withUnsafeMutableBytes { raw in
            for i in stride(from: 0, to: bytes - 1, by: 2) {
                let sample: Int16 = (i / 2) % 4 < 2 ? 4096 : -4096
                raw[i] = UInt8(truncatingIfNeeded: sample)
                raw[i + 1] = UInt8(truncatingIfNeeded: sample >> 8)
            }
        }
        return out
    }

    private static func waitUntil(
        timeoutNs: UInt64 = 2_000_000_000,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = DispatchTime.now().uptimeNanoseconds &+ timeoutNs
        while !condition(), DispatchTime.now().uptimeNanoseconds < deadline {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testSpliceRulesHandleEmptyAppendMiddleInsertPunctuationAndEmoji() {
        let empty = InlineDictationRules.splice(base: "", atUTF16: 0, inserted: "  run tests  ")
        XCTAssertEqual(empty.text, "run tests")
        XCTAssertEqual(empty.insertedRange, NSRange(location: 0, length: 9))
        XCTAssertEqual(empty.cursorUTF16, 9)

        let append = InlineDictationRules.splice(base: "Refactor auth to", atUTF16: 16, inserted: "use tokens")
        XCTAssertEqual(append.text, "Refactor auth to use tokens")
        XCTAssertEqual(append.insertedRange, NSRange(location: 17, length: 10))
        XCTAssertEqual(append.cursorUTF16, 27)

        let middle = InlineDictationRules.splice(base: "Please  now.", atUTF16: 7, inserted: "fix bug")
        XCTAssertEqual(middle.text, "Please fix bug now.")
        XCTAssertEqual(middle.insertedRange, NSRange(location: 7, length: 7))
        XCTAssertEqual(middle.cursorUTF16, 14)

        let beforePunct = InlineDictationRules.splice(base: "Run .", atUTF16: 4, inserted: "all tests")
        XCTAssertEqual(beforePunct.text, "Run all tests.")

        let openParen = InlineDictationRules.splice(base: "Call (", atUTF16: 6, inserted: "handler)")
        XCTAssertEqual(openParen.text, "Call (handler)")

        // Splitting inside the 4-byte emoji surrogate pair must snap safely without crashing.
        let emojiBase = "🚀build"
        let emojiSplit = InlineDictationRules.splice(base: emojiBase, atUTF16: 1, inserted: "fast")
        XCTAssertEqual(emojiSplit.text, "fast 🚀build")

        let blankInsert = InlineDictationRules.splice(base: "keep me", atUTF16: 4, inserted: "   \n ")
        XCTAssertEqual(blankInsert.text, "keep me")
        XCTAssertEqual(blankInsert.insertedRange.length, 0)
    }

    func testHoldToTalkStreamsDimmedPartialThenFinalizesAtCursor() async {
        let engine = InlineMockOnDeviceEngine()
        engine.transcribeReplies = [
            .success(OnDeviceTranscriptionResult(
                text: "use the new",
                verdict: "speech",
                backendName: "metal4+mpp",
                deviceName: "Apple A20 Pro GPU",
                elapsedMs: 18
            )),
            .success(OnDeviceTranscriptionResult(
                text: "use the new helper.",
                verdict: "speech",
                backendName: "metal4+mpp",
                deviceName: "Apple A20 Pro GPU",
                elapsedMs: 22
            )),
        ]

        let peekPcm = Self.makeSpeechLikePcm(bytes: 32_000)
        var updates: [(text: String, cursor: Int, dimmed: NSRange?)] = []
        var autoSendCount = 0

        let controller = InlineDictationController(
            onDeviceEngine: engine,
            loadProviderRaw: { TranscriptionProvider.localCohere.rawValue },
            requestMicPermission: { true },
            startPcmCapture: {},
            peekPcmCapture: { peekPcm },
            stopPcmCapture: { peekPcm },
            sleep: { ns in
                if ns == InlineDictationRules.livePartialIntervalNs {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                } else {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            }
        )
        controller.onApplyDraft = { updates.append(($0, $1, $2)) }
        controller.onAutoSendAfterFinalize = { autoSendCount += 1 }

        controller.beginHoldOrTap(currentDraft: "Refactor auth to  today.", cursorUTF16: 17)
        await Self.waitUntil { controller.isRecording && !updates.isEmpty }

        XCTAssertEqual(engine.warmUpModelIds, [VoiceTranscriptionRules.cohereModelId])
        XCTAssertEqual(updates.last?.text, "Refactor auth to use the new today.")
        XCTAssertEqual(updates.last?.dimmed, NSRange(location: 17, length: 11))
        XCTAssertEqual(controller.livePreviewRange, NSRange(location: 17, length: 11))

        controller.finishRecording(autoSend: false)
        await Self.waitUntil { controller.phase == .idle }

        XCTAssertNil(controller.livePreviewRange)
        XCTAssertEqual(updates.last?.text, "Refactor auth to use the new helper. today.")
        XCTAssertNil(updates.last?.dimmed)
        XCTAssertEqual(updates.last?.cursor, 36)
        XCTAssertEqual(autoSendCount, 0)
    }

    func testTapModePromotionAndSendWhileRecordingAutoSubmits() async {
        let engine = InlineMockOnDeviceEngine()
        engine.transcribeReplies = [
            .success(OnDeviceTranscriptionResult(
                text: "Ship it now",
                verdict: "speech",
                backendName: "metal4+mpp",
                deviceName: "Apple A20 Pro GPU",
                elapsedMs: 15
            )),
        ]
        let pcm = Self.makeSpeechLikePcm(bytes: 16_000)
        var finalText = ""
        var autoSendCount = 0

        let controller = InlineDictationController(
            onDeviceEngine: engine,
            loadProviderRaw: { TranscriptionProvider.localCohere.rawValue },
            requestMicPermission: { true },
            startPcmCapture: {},
            peekPcmCapture: { Data() },
            stopPcmCapture: { pcm },
            sleep: { _ in try? await Task.sleep(nanoseconds: 50_000_000) }
        )
        controller.onApplyDraft = { text, _, _ in finalText = text }
        controller.onAutoSendAfterFinalize = { autoSendCount += 1 }

        controller.beginHoldOrTap(currentDraft: "", cursorUTF16: 0)
        // Simulate quick release before .starting finishes -> should promote to .tap!
        controller.promoteToTapMode()
        await Self.waitUntil {
            if case .recording(.tap, _, _) = controller.phase { return true }
            return false
        }

        controller.finishRecording(autoSend: true)
        await Self.waitUntil { controller.phase == .idle }

        XCTAssertEqual(finalText, "Ship it now")
        XCTAssertEqual(autoSendCount, 1)
    }

    func testCancelRestoresBaseDraftAndManualEditAbortsWithoutOverwriting() async {
        let engine = InlineMockOnDeviceEngine()
        var currentDraft = "Start "
        var currentDimmed: NSRange?

        let controller = InlineDictationController(
            onDeviceEngine: engine,
            loadProviderRaw: { TranscriptionProvider.appleSpeech.rawValue },
            startAppleSpeech: {},
            sleep: { _ in try? await Task.sleep(nanoseconds: 50_000_000) }
        )
        controller.onApplyDraft = { text, _, dimmed in
            currentDraft = text
            currentDimmed = dimmed
        }

        controller.beginHoldOrTap(currentDraft: currentDraft, cursorUTF16: currentDraft.utf16.count)
        await Self.waitUntil { controller.isRecording }

        controller.receiveAppleSpeechPartial("temporary spoken")
        XCTAssertEqual(currentDraft, "Start temporary spoken")
        XCTAssertEqual(currentDimmed, NSRange(location: 6, length: 16))

        controller.cancel()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(currentDraft, "Start ")
        XCTAssertNil(currentDimmed)

        // Start again and simulate user typing manually mid-take: draft must NOT revert.
        controller.beginHoldOrTap(currentDraft: currentDraft, cursorUTF16: currentDraft.utf16.count)
        await Self.waitUntil { controller.isRecording }
        controller.receiveAppleSpeechPartial("dictated")
        currentDraft = "Start dictated manually typed"
        controller.userEditedDraftManually()

        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(controller.livePreviewRange)
        XCTAssertEqual(currentDraft, "Start dictated manually typed")
    }

    func testDownloadLifecycleSilentNoticeAndProviderSwitch() async {
        let total = OnDeviceCohereModelSpec.cohereNano.totalBytes
        let engine = InlineMockOnDeviceEngine()
        engine.statusQueue = [
            HostDictationStatus(
                platformSupported: true, workerAvailable: true,
                modelId: VoiceTranscriptionRules.cohereModelId,
                title: VoiceTranscriptionRules.cohereModelTitle,
                installed: false, phase: "idle", partBytes: 0,
                totalBytes: total, convertedBytes: total, failure: nil
            ),
            HostDictationStatus(
                platformSupported: true, workerAvailable: true,
                modelId: VoiceTranscriptionRules.cohereModelId,
                title: VoiceTranscriptionRules.cohereModelTitle,
                installed: true, phase: "installed", partBytes: total,
                totalBytes: total, convertedBytes: total, failure: nil
            ),
        ]
        var savedProvider: String?
        let silentPcm = Data(count: 16_000) // all zeros -> silent
        var restoredText = "Draft"

        let controller = InlineDictationController(
            onDeviceEngine: engine,
            loadProviderRaw: { TranscriptionProvider.localCohere.rawValue },
            saveProviderRaw: { savedProvider = $0 },
            requestMicPermission: { true },
            startPcmCapture: {},
            peekPcmCapture: { Data() },
            stopPcmCapture: { silentPcm },
            startAppleSpeech: {},
            sleep: { _ in try? await Task.sleep(nanoseconds: 5_000_000) }
        )
        controller.onApplyDraft = { text, _, _ in restoredText = text }

        controller.beginHoldOrTap(currentDraft: restoredText, cursorUTF16: restoredText.utf16.count)
        await Self.waitUntil {
            if case .needsDownload = controller.phase { return true }
            return false
        }

        await controller.downloadModel()
        await Self.waitUntil { controller.isRecording }

        controller.finishRecording(autoSend: false)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(controller.notice, "Didn't catch anything.")
        XCTAssertEqual(restoredText, "Draft")

        await controller.switchProvider(.appleSpeech)
        XCTAssertEqual(savedProvider, TranscriptionProvider.appleSpeech.rawValue)
        XCTAssertEqual(controller.provider, .appleSpeech)
        await Self.waitUntil { controller.isRecording }
        controller.cancel()
    }

    func testInlineDictationLiveMetal4SpliceIfTriggered() async throws {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw XCTSkip("Documents directory unavailable")
        }
        let triggerURL = docs.appendingPathComponent("harness_inline_dictation_test.pcm16")
        guard fm.fileExists(atPath: triggerURL.path) else {
            throw XCTSkip("Live inline dictation device clip not staged")
        }
        defer { try? fm.removeItem(at: triggerURL) }

        let pcmData = try Data(contentsOf: triggerURL)
        let manager = OnDeviceCohereManager.shared
        guard manager.dictationStatus(modelId: VoiceTranscriptionRules.cohereModelId).installed else {
            throw XCTSkip("Cohere Nano must be installed on device")
        }

        var draft = "Refactor auth to "
        var lastDimmed: NSRange?
        let controller = InlineDictationController(
            onDeviceEngine: manager,
            loadProviderRaw: { TranscriptionProvider.localCohere.rawValue },
            requestMicPermission: { true },
            startPcmCapture: {},
            peekPcmCapture: { pcmData },
            stopPcmCapture: { pcmData },
            sleep: { ns in
                try? await Task.sleep(nanoseconds: min(ns, 50_000_000))
            }
        )
        controller.onApplyDraft = { updated, _, dimmed in
            draft = updated
            lastDimmed = dimmed
        }

        controller.beginHoldOrTap(currentDraft: draft, cursorUTF16: draft.utf16.count)
        await Self.waitUntil(timeoutNs: 5_000_000_000) {
            controller.isRecording && lastDimmed != nil
        }
        XCTAssertTrue(draft.hasPrefix("Refactor auth to "), "Live partial must preserve prefix: \(draft)")
        XCTAssertNotNil(lastDimmed, "Live partial must dim unfinalized preview text")

        controller.finishRecording(autoSend: false)
        await Self.waitUntil(timeoutNs: 5_000_000_000) { controller.phase == .idle }
        XCTAssertNil(lastDimmed)
        XCTAssertNil(controller.livePreviewRange)
        XCTAssertGreaterThan(draft.count, "Refactor auth to ".count)
        print("LIVE_INLINE_NANO backend=\(controller.activeBackendSummary ?? "") draft=\"\(draft)\"")

        await manager.runtime.unload()
    }

    func testFreshControllerDefaultsToOnDeviceCohereWithoutMacHost() async {
        let engine = InlineMockOnDeviceEngine()
        let controller = InlineDictationController(
            transport: nil,
            onDeviceEngine: engine,
            devices: [],
            deviceOnline: { _ in false },
            loadProviderRaw: { nil },
            requestMicPermission: { true },
            startPcmCapture: {},
            sleep: { _ in try? await Task.sleep(nanoseconds: 5_000_000) }
        )
        XCTAssertEqual(controller.provider, .localCohere)
        controller.beginHoldOrTap(currentDraft: "", cursorUTF16: 0)
        await Self.waitUntil { controller.isRecording }
        XCTAssertTrue(controller.isRecording)
        controller.cancel()
    }

    func testReleasingWhileAwaitingMicPermissionPromotesToTapInsteadOfCancelling() async {
        let engine = InlineMockOnDeviceEngine()
        var permCont: CheckedContinuation<Bool, Never>?
        let controller = InlineDictationController(
            onDeviceEngine: engine,
            loadProviderRaw: { TranscriptionProvider.localCohere.rawValue },
            requestMicPermission: {
                await withCheckedContinuation { cont in
                    permCont = cont
                }
            },
            startPcmCapture: {},
            sleep: { _ in try? await Task.sleep(nanoseconds: 5_000_000) }
        )

        controller.beginHoldOrTap(currentDraft: "", cursorUTF16: 0)
        await Self.waitUntil { permCont != nil }
        XCTAssertEqual(controller.phase, .starting)

        // Simulates lifting finger (>= 0.28s) while OS microphone permission dialog is open.
        controller.finishRecording(autoSend: false)
        XCTAssertEqual(controller.phase, .starting, "must not cancel take while permission sheet is open")

        permCont?.resume(returning: true)
        await Self.waitUntil {
            if case .recording(.tap, _, _) = controller.phase { return true }
            return false
        }
        controller.cancel()
    }

    func testMissingDesktopWorkerSaysUpdateCodeGraff() async {
        let transport = InlineMockDesktopTransport()
        let unsupportedTransport = InlineUnsupportedDesktopTransport()
        _ = transport
        let controller = InlineDictationController(
            transport: unsupportedTransport,
            chatHostId: "mac-1",
            devices: [DeviceRow(id: "mac-1", name: "Studio Mac", platform: "macos")],
            deviceOnline: { $0 == "mac-1" },
            loadProviderRaw: { TranscriptionProvider.desktopCohere.rawValue },
            requestMicPermission: { true },
            sleep: { _ in }
        )
        controller.beginHoldOrTap(currentDraft: "", cursorUTF16: 0)
        await Self.waitUntil {
            if case .error = controller.phase { return true }
            return false
        }
        if case .error(let msg) = controller.phase {
            XCTAssertTrue(msg.contains("Update CodeGraff on Studio Mac"), msg)
        } else {
            XCTFail("expected error phase")
        }
    }

    func testVoiceAudioSessionCoordinatorGuardsStaleDeactivation() throws {
        var events: [String] = []
        let coordinator = VoiceAudioSessionCoordinator(
            activateHandler: { mode in
                events.append("activate:\(mode.rawValue)")
            },
            deactivateHandler: {
                events.append("deactivate")
            }
        )

        let token1 = try coordinator.activate(mode: .spokenAudio)
        let token2 = try coordinator.activate(mode: .voiceChat)

        // Stale token1 deactivation must be ignored because token2 is now active.
        coordinator.deactivateAsync(token: token1)
        coordinator.waitForPendingWorkForTesting()
        XCTAssertEqual(events, ["activate:AVAudioSessionModeSpokenAudio", "activate:AVAudioSessionModeVoiceChat"])

        // Current token2 deactivation must execute.
        coordinator.deactivateAsync(token: token2)
        coordinator.waitForPendingWorkForTesting()
        XCTAssertEqual(events.last, "deactivate")
    }
}

@MainActor
private final class InlineUnsupportedDesktopTransport: DesktopDictationTransport {
    func dictationStatus(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        HostDictationStatus(
            platformSupported: true,
            workerAvailable: false,
            modelId: modelId ?? VoiceTranscriptionRules.cohereModelId,
            title: VoiceTranscriptionRules.cohereModelTitle,
            installed: false,
            phase: "idle",
            partBytes: 0,
            totalBytes: VoiceTranscriptionRules.cohereModelBytes,
            convertedBytes: VoiceTranscriptionRules.cohereConvertedBytes,
            failure: nil
        )
    }
    func downloadDictationModel(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        try await dictationStatus(deviceId: deviceId, modelId: modelId)
    }
    func cancelDictationDownload(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        try await dictationStatus(deviceId: deviceId, modelId: modelId)
    }
    func removeDictationModel(deviceId: String, modelId: String?) async throws -> HostDictationStatus {
        try await dictationStatus(deviceId: deviceId, modelId: modelId)
    }
    func stageAudioChunk(deviceId: String, takeId: String, seq: Int, audioBase64: String) async throws {}
    func transcribeAudio(deviceId: String, takeId: String?, audioBase64: String?, format: String, sampleRate: Int, modelId: String?) async throws -> TranscribeAudioReply {
        TranscribeAudioReply(text: "", verdict: "silent")
    }
}
