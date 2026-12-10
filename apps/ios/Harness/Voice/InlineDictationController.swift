// Inline Hex + Claude Code-style voice dictation: hold-to-talk or tap-to-toggle
// directly into the composer draft at the cursor, with dimmed live partials and
// instant Metal 4 / Mac / Apple Speech finalization.

import AVFoundation
import Foundation
import Observation
import Speech
import UIKit

enum InlineDictationRules {
    enum Mode: Equatable, Sendable {
        case hold
        case tap
    }

    enum Phase: Equatable, Sendable {
        case idle
        case starting
        case recording(mode: Mode, elapsedSec: Int, partialText: String)
        case transcribing(partialText: String)
        case needsDownload(hostId: String, hostName: String, totalBytes: UInt64)
        case downloading(hostId: String, hostName: String, partBytes: UInt64, totalBytes: UInt64)
        case error(String)
    }

    struct SpliceResult: Equatable, Sendable {
        let text: String
        let insertedRange: NSRange
        let cursorUTF16: Int
    }

    static let holdThresholdSec: TimeInterval = 0.28
    static let slideCancelThresholdPt: CGFloat = 64
    static let waveformBarCount = 18
    static let livePartialIntervalNs: UInt64 = 650_000_000
    static let livePartialMinAudioBytes = 22_400 // ~0.7 s at 16 kHz PCM16
    static let livePartialMinDeltaBytes = 12_800 // ~0.4 s
    static let livePartialMaxAudioBytes = 704_000 // ~22 s cap on periodic partials
    static let idleUnload2BDelayNs: UInt64 = 30_000_000_000

    private static let noLeadingSpaceChars: Set<Character> = ["(", "[", "{", "\"", "“", "‘", "'", "`"]
    private static let noTrailingSpaceChars: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "\"", "”", "’", "'"]

    static func formatElapsed(_ seconds: Int) -> String {
        let clamped = max(seconds, 0)
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    static func shouldStreamPartials(for provider: TranscriptionProvider) -> Bool {
        switch provider {
        case .localCohere, .appleSpeech:
            return true
        case .localCohere2B, .desktopParakeet, .desktopCohere, .desktopCohere2B:
            return false
        }
    }

    /// Splices `raw` into `base` at UTF-16 `offset` with smart boundary spacing,
    /// returning the full text, the UTF-16 range of the inserted words alone (for
    /// dimmed live preview styling), and the cursor offset immediately after them.
    static func splice(base: String, atUTF16 offset: Int, inserted raw: String) -> SpliceResult {
        let safeIdx = safeStringIndex(in: base, utf16Offset: offset)
        let prefix = String(base[..<safeIdx])
        let suffix = String(base[safeIdx...])
        let prefixUTF16 = prefix.utf16.count

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SpliceResult(
                text: base,
                insertedRange: NSRange(location: prefixUTF16, length: 0),
                cursorUTF16: prefixUTF16
            )
        }

        let leadingSpace: String
        if let lastChar = prefix.last,
           !lastChar.isWhitespace && !lastChar.isNewline && !noLeadingSpaceChars.contains(lastChar) {
            leadingSpace = " "
        } else {
            leadingSpace = ""
        }

        let trailingSpace: String
        if let firstChar = suffix.first,
           !firstChar.isWhitespace && !firstChar.isNewline && !noTrailingSpaceChars.contains(firstChar) {
            trailingSpace = " "
        } else {
            trailingSpace = ""
        }

        let resultText = prefix + leadingSpace + trimmed + trailingSpace + suffix
        let insertedStartUTF16 = prefixUTF16 + leadingSpace.utf16.count
        let insertedLenUTF16 = trimmed.utf16.count
        let range = NSRange(location: insertedStartUTF16, length: insertedLenUTF16)
        return SpliceResult(
            text: resultText,
            insertedRange: range,
            cursorUTF16: NSMaxRange(range)
        )
    }

    private static func safeStringIndex(in text: String, utf16Offset: Int) -> String.Index {
        var pos = min(max(utf16Offset, 0), text.utf16.count)
        while pos > 0 {
            let utf16Idx = text.utf16.index(text.utf16.startIndex, offsetBy: pos)
            if let aligned = utf16Idx.samePosition(in: text) {
                return aligned
            }
            pos -= 1
        }
        return text.startIndex
    }
}

@MainActor
@Observable
final class InlineDictationController {
    private(set) var phase: InlineDictationRules.Phase = .idle
    private(set) var audioLevels: [Double] = Array(repeating: 0, count: InlineDictationRules.waveformBarCount)
    private(set) var audioLevel: Double = 0
    private(set) var provider: TranscriptionProvider = .localCohere
    private(set) var activeHostName: String?
    private(set) var activeBackendSummary: String?
    private(set) var notice: String?
    private(set) var livePreviewRange: NSRange?
    private(set) var slidingToCancel = false
    private(set) var isStartingDownload = false

    @ObservationIgnored var onApplyDraft: ((String, Int, NSRange?) -> Void)?
    @ObservationIgnored var onAutoSendAfterFinalize: (() -> Void)?

    var isActive: Bool {
        switch phase {
        case .idle:
            return false
        case .starting, .recording, .transcribing, .needsDownload, .downloading, .error:
            return true
        }
    }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    var isTranscribing: Bool {
        if case .transcribing = phase { return true }
        return false
    }

    var showsOverlay: Bool {
        isActive || (notice != nil && !notice!.isEmpty)
    }

    @ObservationIgnored private var transport: (any DesktopDictationTransport)?
    @ObservationIgnored private let onDeviceEngineOverride: (any OnDeviceDictationEngine)?
    @ObservationIgnored private var chatHostId: String?
    @ObservationIgnored private var devices: [DeviceRow]
    @ObservationIgnored private var deviceOnline: (String) -> Bool
    @ObservationIgnored private let loadProviderRaw: (() -> String?)?
    @ObservationIgnored private let saveProviderRaw: ((String) -> Void)?
    @ObservationIgnored private let requestMicPermissionOverride: (() async -> Bool)?
    @ObservationIgnored private let startPcmCaptureOverride: (() throws -> Void)?
    @ObservationIgnored private let peekPcmCaptureOverride: (() -> Data)?
    @ObservationIgnored private let stopPcmCaptureOverride: (() -> Data)?
    @ObservationIgnored private let startAppleSpeechOverride: (() -> Void)?
    @ObservationIgnored private let sleepOverride: (@Sendable (UInt64) async -> Void)?

    @ObservationIgnored private var baseText = ""
    @ObservationIgnored private var insertionUTF16 = 0
    @ObservationIgnored private var hasSnapshot = false
    @ObservationIgnored private var activeHostId: String?
    @ObservationIgnored private var pendingMode: InlineDictationRules.Mode = .hold
    @ObservationIgnored private var pendingCancelOnStart = false

    @ObservationIgnored private var generation: Int = 0
    @ObservationIgnored private var captureGeneration: Int = 0
    @ObservationIgnored private var downloadGeneration: Int = 0

    @ObservationIgnored private var pcmData = Data()
    @ObservationIgnored private var isCapturingPcm = false
    @ObservationIgnored private var recordingStartMs: Int64 = 0
    @ObservationIgnored private var partialInFlight = false
    @ObservationIgnored private var lastPartialByteCount = 0
    @ObservationIgnored private var latestApplePartial = ""

    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var partialTask: Task<Void, Never>?
    @ObservationIgnored private var noticeDismissTask: Task<Void, Never>?
    @ObservationIgnored private var idleUnloadTask: Task<Void, Never>?
    @ObservationIgnored private var downloadPollTask: Task<Void, Never>?
    @ObservationIgnored private var activeAudioSessionToken: UInt64?
    @ObservationIgnored private var awaitingMicPermissionDepth = 0
    private var awaitingMicPermission: Bool { awaitingMicPermissionDepth > 0 }

    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private var speechRecognizer = SFSpeechRecognizer()
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?

    init(
        transport: (any DesktopDictationTransport)? = nil,
        onDeviceEngine: (any OnDeviceDictationEngine)? = nil,
        chatHostId: String? = nil,
        devices: [DeviceRow] = [],
        deviceOnline: @escaping (String) -> Bool = { _ in false },
        loadProviderRaw: (() -> String?)? = nil,
        saveProviderRaw: ((String) -> Void)? = nil,
        requestMicPermission: (() async -> Bool)? = nil,
        startPcmCapture: (() throws -> Void)? = nil,
        peekPcmCapture: (() -> Data)? = nil,
        stopPcmCapture: (() -> Data)? = nil,
        startAppleSpeech: (() -> Void)? = nil,
        sleep: (@Sendable (UInt64) async -> Void)? = nil
    ) {
        self.transport = transport
        self.onDeviceEngineOverride = onDeviceEngine
        self.chatHostId = chatHostId
        self.devices = devices
        self.deviceOnline = deviceOnline
        self.loadProviderRaw = loadProviderRaw
        self.saveProviderRaw = saveProviderRaw
        self.requestMicPermissionOverride = requestMicPermission
        self.startPcmCaptureOverride = startPcmCapture
        self.peekPcmCaptureOverride = peekPcmCapture
        self.stopPcmCaptureOverride = stopPcmCapture
        self.startAppleSpeechOverride = startAppleSpeech
        self.sleepOverride = sleep
        self.provider = VoiceTranscriptionRules.resolveProvider(storedRaw: Self.providerRaw(using: loadProviderRaw))
    }

    func configureHost(
        transport: (any DesktopDictationTransport)?,
        chatHostId: String?,
        devices: [DeviceRow],
        deviceOnline: @escaping (String) -> Bool
    ) {
        self.transport = transport
        self.chatHostId = chatHostId
        self.devices = devices
        self.deviceOnline = deviceOnline
    }

    func beginHoldOrTap(currentDraft: String, cursorUTF16: Int) {
        switch phase {
        case .starting, .recording, .transcribing, .downloading:
            return
        case .idle, .needsDownload, .error:
            break
        }

        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        noticeDismissTask?.cancel()
        noticeDismissTask = nil

        baseText = currentDraft
        insertionUTF16 = min(max(cursorUTF16, 0), currentDraft.utf16.count)
        hasSnapshot = true
        pendingMode = .hold
        pendingCancelOnStart = false
        awaitingMicPermissionDepth = 0
        slidingToCancel = false
        notice = nil
        livePreviewRange = nil
        latestApplePartial = ""
        activeBackendSummary = nil
        resetLevels()

        generation &+= 1
        captureGeneration &+= 1
        downloadGeneration &+= 1
        let gen = generation

        provider = VoiceTranscriptionRules.resolveProvider(storedRaw: resolvedProviderRaw())
        phase = .starting

        Task { @MainActor [weak self] in
            await self?.startFlow(generation: gen)
        }
    }

    func promoteToTapMode() {
        switch phase {
        case .starting:
            pendingMode = .tap
            pendingCancelOnStart = false
        case .recording(.hold, let elapsedSec, let partialText):
            slidingToCancel = false
            phase = .recording(mode: .tap, elapsedSec: elapsedSec, partialText: partialText)
        default:
            break
        }
    }

    func setSlidingToCancel(_ sliding: Bool) {
        if slidingToCancel != sliding {
            slidingToCancel = sliding
        }
    }

    func finishRecording(autoSend: Bool = false) {
        if case .starting = phase {
            if awaitingMicPermission {
                promoteToTapMode()
            } else {
                pendingCancelOnStart = true
                cancel()
            }
            return
        }
        guard case .recording(_, _, let partialText) = phase else { return }

        slidingToCancel = false
        captureGeneration &+= 1
        let activeProvider = provider
        let gen = generation

        if activeProvider == .appleSpeech {
            teardownCapture()
            deactivateAudioSessionIfNeeded()
            resetLevels()

            let rawFinal = (latestApplePartial.isEmpty ? partialText : latestApplePartial)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawFinal.isEmpty else {
                restoreSnapshot()
                showTransientNotice("Didn't catch anything.")
                phase = .idle
                return
            }

            let shared = KeyboardBridge.shared.settings
            if shared.translateEnabled {
                phase = .transcribing(partialText: rawFinal)
                Task { @MainActor [weak self] in
                    guard let self, generation == gen else { return }
                    let finalText = await applySharedFormattingAndTranslationIfEnabled(rawFinal)
                    guard generation == gen else { return }
                    let spliced = InlineDictationRules.splice(base: baseText, atUTF16: insertionUTF16, inserted: finalText)
                    livePreviewRange = nil
                    hasSnapshot = false
                    phase = .idle
                    onApplyDraft?(spliced.text, spliced.cursorUTF16, nil)
                    playSuccessHaptic()
                    if autoSend {
                        onAutoSendAfterFinalize?()
                    }
                }
                return
            }

            let finalText = applySharedFormattingSyncIfEnabled(rawFinal, settings: shared)
            let spliced = InlineDictationRules.splice(base: baseText, atUTF16: insertionUTF16, inserted: finalText)
            livePreviewRange = nil
            hasSnapshot = false
            phase = .idle
            onApplyDraft?(spliced.text, spliced.cursorUTF16, nil)
            playSuccessHaptic()
            if autoSend {
                onAutoSendAfterFinalize?()
            }
            return
        }

        let capturedPcm = stopAndDrainPcmCapture()
        deactivateAudioSessionIfNeeded()
        resetLevels()

        let cappedCount = min(capturedPcm.count, VoiceCaptureRules.maxAudioBytes) & ~1
        let trimmedPcm = cappedCount < capturedPcm.count ? capturedPcm.prefix(cappedCount) : capturedPcm

        guard trimmedPcm.count >= VoiceCaptureRules.minTakeSamples * 2 else {
            restoreSnapshot()
            showTransientNotice("Didn't catch anything.")
            phase = .idle
            return
        }

        let pcmCopy = Data(trimmedPcm)
        if VoiceCaptureRules.isSilent(pcm16Data: pcmCopy) {
            restoreSnapshot()
            showTransientNotice("Didn't catch anything.")
            phase = .idle
            return
        }

        phase = .transcribing(partialText: partialText)
        Task { @MainActor [weak self] in
            await self?.runFinalTranscription(
                pcmData: pcmCopy,
                activeProvider: activeProvider,
                partialFallback: partialText,
                generation: gen,
                autoSend: autoSend
            )
        }
    }

    func cancel() {
        let wasActiveTake = hasSnapshot
        generation &+= 1
        captureGeneration &+= 1
        downloadGeneration &+= 1
        pendingCancelOnStart = false
        slidingToCancel = false
        isStartingDownload = false
        downloadPollTask?.cancel()
        downloadPollTask = nil
        teardownCapture()
        deactivateAudioSessionIfNeeded()
        resetLevels()
        if wasActiveTake {
            restoreSnapshot()
        } else {
            livePreviewRange = nil
        }
        phase = .idle
    }

    func userEditedDraftManually() {
        switch phase {
        case .recording, .transcribing:
            generation &+= 1
            captureGeneration &+= 1
            pendingCancelOnStart = false
            slidingToCancel = false
            teardownCapture()
            deactivateAudioSessionIfNeeded()
            resetLevels()
            livePreviewRange = nil
            hasSnapshot = false
            phase = .idle
        default:
            break
        }
    }

    func switchProvider(_ next: TranscriptionProvider) async {
        saveProvider(next)
        provider = next
        activeBackendSummary = nil
        notice = nil
        slidingToCancel = false
        isStartingDownload = false
        downloadPollTask?.cancel()
        downloadPollTask = nil
        captureGeneration &+= 1
        downloadGeneration &+= 1
        teardownCapture()
        deactivateAudioSessionIfNeeded()
        resetLevels()

        if hasSnapshot {
            onApplyDraft?(baseText, insertionUTF16, nil)
        }
        livePreviewRange = nil
        latestApplePartial = ""
        pendingMode = .tap
        pendingCancelOnStart = false

        generation &+= 1
        let gen = generation
        phase = .starting
        await startFlow(generation: gen)
    }

    func downloadModel() async {
        let activeProvider = provider
        guard !isStartingDownload, activeProvider.usesPcmCapture else { return }
        if case .downloading = phase { return }

        downloadGeneration &+= 1
        let gen = generation
        let dlGen = downloadGeneration

        if activeProvider.isOnDeviceLocal {
            guard let modelId = activeProvider.modelId else { return }
            isStartingDownload = true
            notice = nil
            defer {
                if generation == gen && downloadGeneration == dlGen {
                    isStartingDownload = false
                }
            }
            do {
                let status = try await resolvedOnDeviceEngine().downloadDictationModel(modelId: modelId)
                guard generation == gen, downloadGeneration == dlGen, provider == activeProvider else { return }
                await handleDownloadStatus(
                    status,
                    for: activeProvider,
                    hostId: SessionVoiceManager.localDeviceHostId,
                    hostName: SessionVoiceManager.localDeviceHostName,
                    generation: gen,
                    downloadGen: dlGen
                )
            } catch {
                guard generation == gen, downloadGeneration == dlGen, provider == activeProvider else { return }
                phase = .error(describeUserFacingError(error))
            }
            return
        }

        guard let (hostId, hostName) = resolveTargetHostIdAndName() else {
            phase = .error("No Mac is signed in to run \(activeProvider.shortName). Switch to Cohere (On-device) or Apple Speech.")
            return
        }
        guard let transport else {
            phase = .error("Not connected to \(hostName).")
            return
        }

        isStartingDownload = true
        notice = nil
        defer {
            if generation == gen && downloadGeneration == dlGen {
                isStartingDownload = false
            }
        }
        do {
            let status = try await transport.downloadDictationModel(deviceId: hostId, modelId: activeProvider.modelId)
            guard generation == gen, downloadGeneration == dlGen, provider == activeProvider else { return }
            await handleDownloadStatus(
                status,
                for: activeProvider,
                hostId: hostId,
                hostName: hostName,
                generation: gen,
                downloadGen: dlGen
            )
        } catch {
            guard generation == gen, downloadGeneration == dlGen, provider == activeProvider else { return }
            phase = .error(VoiceTranscriptionRules.failureMessage(error, deviceName: hostName, provider: activeProvider))
        }
    }

    func cancelDownload() async {
        downloadGeneration &+= 1
        downloadPollTask?.cancel()
        downloadPollTask = nil
        isStartingDownload = false
        let activeProvider = provider
        let gen = generation
        guard activeProvider.usesPcmCapture else {
            phase = .idle
            return
        }
        if activeProvider.isOnDeviceLocal, let modelId = activeProvider.modelId {
            _ = await resolvedOnDeviceEngine().cancelDictationDownload(modelId: modelId)
        } else if let (hostId, _) = resolveTargetHostIdAndName(), let transport {
            _ = try? await transport.cancelDictationDownload(deviceId: hostId, modelId: activeProvider.modelId)
        }
        guard generation == gen else { return }
        hasSnapshot = false
        phase = .idle
    }

    func dismissBanner() {
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        notice = nil
        cancel()
    }

    func retry() async {
        notice = nil
        pendingMode = .tap
        pendingCancelOnStart = false
        generation &+= 1
        captureGeneration &+= 1
        downloadGeneration &+= 1
        let gen = generation
        phase = .starting
        await startFlow(generation: gen)
    }

    func teardown() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        downloadPollTask?.cancel()
        downloadPollTask = nil
        generation &+= 1
        captureGeneration &+= 1
        downloadGeneration &+= 1
        teardownCapture()
        deactivateAudioSessionIfNeeded()
        resetLevels()
        if livePreviewRange != nil, hasSnapshot {
            restoreSnapshot()
        } else {
            livePreviewRange = nil
            hasSnapshot = false
        }
        phase = .idle
        if provider == .localCohere2B {
            resolvedOnDeviceEngine().unloadModel()
        }
    }

    // MARK: - Test / Speech Callbacks

    func receiveAppleSpeechPartial(_ text: String, isFinal: Bool = false) {
        guard provider == .appleSpeech else { return }
        latestApplePartial = text
        if case .recording(let mode, let elapsedSec, _) = phase {
            applyLivePartial(text, mode: mode, elapsedSec: elapsedSec)
        }
        if isFinal, case .recording = phase {
            finishRecording(autoSend: false)
        }
    }

    func pushSampleLevel(_ level: Double) {
        let clamped = min(max(level, 0), 1)
        audioLevel = clamped
        if !audioLevels.isEmpty {
            audioLevels.removeFirst()
        }
        audioLevels.append(clamped)
    }

    // MARK: - Pipeline Implementation

    private func startFlow(generation gen: Int) async {
        let activeProvider = provider
        switch activeProvider {
        case .localCohere, .localCohere2B:
            activeHostId = nil
            activeHostName = nil
            let micGranted = await requestMicPermissionOnly()
            guard generation == gen, provider == activeProvider, !pendingCancelOnStart else { return }
            guard micGranted else {
                hasSnapshot = false
                phase = .error("Enable Microphone access in Settings to dictate.")
                return
            }
            guard let modelId = activeProvider.modelId else { return }
            let status = resolvedOnDeviceEngine().dictationStatus(modelId: modelId)
            await handleDownloadStatus(
                status,
                for: activeProvider,
                hostId: SessionVoiceManager.localDeviceHostId,
                hostName: SessionVoiceManager.localDeviceHostName,
                generation: gen,
                downloadGen: downloadGeneration
            )

        case .desktopParakeet, .desktopCohere, .desktopCohere2B:
            let selection = VoiceTranscriptionRules.selectHost(
                chatHostId: chatHostId,
                devices: devices,
                online: deviceOnline
            )
            switch selection.status {
            case .noMacHost:
                activeHostId = nil
                activeHostName = nil
                hasSnapshot = false
                phase = .error("No Mac is signed in to run \(activeProvider.shortName). Switch to Cohere (On-device) or Apple Speech.")
                return
            case .offlineHost:
                let hostId = selection.deviceId ?? ""
                let name = deviceName(for: hostId)
                activeHostId = hostId
                activeHostName = name
                hasSnapshot = false
                phase = .error("\(name) is offline. Wake it to use \(activeProvider.shortName), or switch providers.")
                return
            case .readyHost:
                break
            }

            let hostId = selection.deviceId ?? ""
            let hostName = deviceName(for: hostId)
            activeHostId = hostId
            activeHostName = hostName
            guard let transport else {
                hasSnapshot = false
                phase = .error("Not connected to \(hostName).")
                return
            }
            let micGranted = await requestMicPermissionOnly()
            guard generation == gen, provider == activeProvider, !pendingCancelOnStart else { return }
            guard micGranted else {
                hasSnapshot = false
                phase = .error("Enable Microphone access in Settings to dictate.")
                return
            }
            do {
                let status = try await transport.dictationStatus(deviceId: hostId, modelId: activeProvider.modelId)
                guard generation == gen, provider == activeProvider, !pendingCancelOnStart else { return }
                await handleDownloadStatus(
                    status,
                    for: activeProvider,
                    hostId: hostId,
                    hostName: hostName,
                    generation: gen,
                    downloadGen: downloadGeneration
                )
            } catch {
                guard generation == gen, provider == activeProvider, !pendingCancelOnStart else { return }
                hasSnapshot = false
                phase = .error(VoiceTranscriptionRules.failureMessage(error, deviceName: hostName, provider: activeProvider))
            }

        case .appleSpeech:
            activeHostId = nil
            activeHostName = nil
            if startAppleSpeechOverride == nil {
                let granted = await requestAppleSpeechPermissions()
                guard generation == gen, provider == .appleSpeech, !pendingCancelOnStart else { return }
                guard granted else {
                    hasSnapshot = false
                    phase = .error("Microphone and Speech Recognition access are required for Apple Speech.")
                    return
                }
            }
            guard generation == gen, provider == .appleSpeech, !pendingCancelOnStart else { return }
            beginAppleSpeechCapture()
        }
    }

    private func handleDownloadStatus(
        _ status: HostDictationStatus,
        for activeProvider: TranscriptionProvider,
        hostId: String,
        hostName: String,
        generation gen: Int,
        downloadGen dlGen: Int
    ) async {
        guard generation == gen, downloadGeneration == dlGen, provider == activeProvider else { return }
        let total = status.totalBytes > 0 ? status.totalBytes : activeProvider.defaultBytes
        switch VoiceTranscriptionRules.hostAction(status: status) {
        case .unsupported:
            hasSnapshot = false
            if activeProvider.isOnDeviceLocal {
                phase = .error("\(activeProvider.shortName) requires Metal support on this device. Switch to Apple Speech.")
            } else if !status.platformSupported {
                phase = .error("\(activeProvider.shortName) requires an Apple Silicon Mac (\(hostName) doesn't support it).")
            } else {
                phase = .error("\(activeProvider.shortName) worker isn't available on \(hostName). Update CodeGraff on \(hostName).")
            }
        case .needsDownload:
            if let failure = status.failure, !failure.isEmpty {
                phase = .error(failure)
            } else {
                phase = .needsDownload(hostId: hostId, hostName: hostName, totalBytes: total)
            }
        case .waitDownload:
            phase = .downloading(
                hostId: hostId,
                hostName: hostName,
                partBytes: status.partBytes,
                totalBytes: total
            )
            startDownloadPoll(
                for: activeProvider,
                hostId: hostId,
                hostName: hostName,
                generation: gen,
                downloadGen: dlGen
            )
        case .listen:
            beginPcmCapture()
        }
    }

    private func startDownloadPoll(
        for activeProvider: TranscriptionProvider,
        hostId: String,
        hostName: String,
        generation gen: Int,
        downloadGen dlGen: Int
    ) {
        downloadPollTask?.cancel()
        downloadPollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if !activeProvider.isOnDeviceLocal && self.transport == nil { return }
            while !Task.isCancelled && self.generation == gen && self.downloadGeneration == dlGen && self.provider == activeProvider {
                await self.sleepFor(nanoseconds: 500_000_000)
                guard !Task.isCancelled, self.generation == gen, self.downloadGeneration == dlGen, self.provider == activeProvider else { return }
                do {
                    let status: HostDictationStatus
                    if activeProvider.isOnDeviceLocal {
                        guard let modelId = activeProvider.modelId else { return }
                        status = self.resolvedOnDeviceEngine().dictationStatus(modelId: modelId)
                    } else {
                        guard let transport = self.transport else { return }
                        status = try await transport.dictationStatus(deviceId: hostId, modelId: activeProvider.modelId)
                    }
                    guard !Task.isCancelled, self.generation == gen, self.downloadGeneration == dlGen, self.provider == activeProvider else { return }
                    let total = status.totalBytes > 0 ? status.totalBytes : activeProvider.defaultBytes
                    switch VoiceTranscriptionRules.hostAction(status: status) {
                    case .waitDownload:
                        self.phase = .downloading(
                            hostId: hostId,
                            hostName: hostName,
                            partBytes: status.partBytes,
                            totalBytes: total
                        )
                    case .listen:
                        self.beginPcmCapture()
                        return
                    case .needsDownload:
                        if let failure = status.failure, !failure.isEmpty {
                            self.phase = .error(failure)
                        } else {
                            self.phase = .needsDownload(hostId: hostId, hostName: hostName, totalBytes: total)
                        }
                        return
                    case .unsupported:
                        self.phase = .error("\(activeProvider.shortName) isn't supported on \(hostName).")
                        return
                    }
                } catch {
                    guard !Task.isCancelled, self.generation == gen, self.downloadGeneration == dlGen, self.provider == activeProvider else { return }
                    self.phase = .error(VoiceTranscriptionRules.failureMessage(error, deviceName: hostName, provider: activeProvider))
                    return
                }
            }
        }
    }

    private func beginPcmCapture() {
        teardownCapture()
        guard !pendingCancelOnStart else {
            pendingCancelOnStart = false
            cancel()
            return
        }

        captureGeneration &+= 1
        let capGen = captureGeneration
        let activeProvider = provider
        let mode = pendingMode
        recordingStartMs = Self.nowMs()
        lastPartialByteCount = 0
        partialInFlight = false
        pcmData = Data()

        if let startPcmCaptureOverride {
            do {
                try startPcmCaptureOverride()
                isCapturingPcm = true
                phase = .recording(mode: mode, elapsedSec: 0, partialText: "")
                startTimerLoop(captureGen: capGen)
                startWarmUpIfLocal(activeProvider)
                if InlineDictationRules.shouldStreamPartials(for: activeProvider) {
                    startPartialLoop(activeProvider: activeProvider, generation: generation, captureGen: capGen)
                }
            } catch {
                hasSnapshot = false
                phase = .error("Could not start microphone capture: \(error.localizedDescription)")
            }
            return
        }

        do {
            activeAudioSessionToken = try VoiceAudioSessionCoordinator.shared.activate(mode: .spokenAudio)
            audioEngine.reset()
            let inputNode = audioEngine.inputNode
            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                isCapturingPcm = false
                deactivateAudioSessionIfNeeded()
                hasSnapshot = false
                phase = .error("No microphone input is available on this device.")
                return
            }
            guard let converterBox = InlinePcmConverter(from: inputFormat) else {
                deactivateAudioSessionIfNeeded()
                hasSnapshot = false
                phase = .error("Could not configure 16 kHz microphone converter.")
                return
            }

            isCapturingPcm = true
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
                let level = Self.normalizedRMS(buffer: buffer)
                guard let converted = converterBox.convert(buffer) else { return }
                Task { @MainActor [weak self] in
                    self?.appendCapturedPcm(converted, level: level, captureGen: capGen)
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            phase = .recording(mode: mode, elapsedSec: 0, partialText: "")
            startTimerLoop(captureGen: capGen)
            startWarmUpIfLocal(activeProvider)
            if InlineDictationRules.shouldStreamPartials(for: activeProvider) {
                startPartialLoop(activeProvider: activeProvider, generation: generation, captureGen: capGen)
            }
        } catch {
            isCapturingPcm = false
            deactivateAudioSessionIfNeeded()
            hasSnapshot = false
            phase = .error("Could not start microphone capture: \(error.localizedDescription)")
        }
    }

    private func beginAppleSpeechCapture() {
        teardownCapture()
        guard !pendingCancelOnStart else {
            pendingCancelOnStart = false
            cancel()
            return
        }

        captureGeneration &+= 1
        let capGen = captureGeneration
        let mode = pendingMode
        recordingStartMs = Self.nowMs()
        latestApplePartial = ""

        if let startAppleSpeechOverride {
            startAppleSpeechOverride()
            phase = .recording(mode: mode, elapsedSec: 0, partialText: "")
            startTimerLoop(captureGen: capGen)
            return
        }

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            hasSnapshot = false
            phase = .error("Apple Speech recognition is currently unavailable on this device.")
            return
        }

        do {
            activeAudioSessionToken = try VoiceAudioSessionCoordinator.shared.activate(mode: .spokenAudio)
            audioEngine.reset()
            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                deactivateAudioSessionIfNeeded()
                hasSnapshot = false
                phase = .error("No microphone input is available on this device.")
                return
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            self.recognitionRequest = request

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                let level = Self.normalizedRMS(buffer: buffer)
                Task { @MainActor [weak self] in
                    guard let self, self.captureGeneration == capGen, case .recording = self.phase else { return }
                    self.pushSampleLevel(level)
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            phase = .recording(mode: mode, elapsedSec: 0, partialText: "")
            startTimerLoop(captureGen: capGen)

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.captureGeneration == capGen, case .recording = self.phase else { return }
                    if let result {
                        self.receiveAppleSpeechPartial(
                            result.bestTranscription.formattedString,
                            isFinal: result.isFinal
                        )
                    }
                }
            }
        } catch {
            deactivateAudioSessionIfNeeded()
            hasSnapshot = false
            phase = .error("Could not start microphone capture: \(error.localizedDescription)")
        }
    }

    private func startWarmUpIfLocal(_ activeProvider: TranscriptionProvider) {
        guard activeProvider.isOnDeviceLocal, let modelId = activeProvider.modelId else { return }
        let engine = resolvedOnDeviceEngine()
        Task { @MainActor in
            await engine.warmUp(modelId: modelId)
        }
    }

    private func startTimerLoop(captureGen capGen: Int) {
        timerTask?.cancel()
        timerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.captureGeneration == capGen {
                await self.sleepFor(nanoseconds: 250_000_000)
                guard !Task.isCancelled,
                      self.captureGeneration == capGen,
                      case .recording(let mode, _, let partialText) = self.phase else { return }
                let elapsed = Int(max(0, Self.nowMs() - self.recordingStartMs) / 1000)
                self.phase = .recording(mode: mode, elapsedSec: elapsed, partialText: partialText)
            }
        }
    }

    private func startPartialLoop(
        activeProvider: TranscriptionProvider,
        generation gen: Int,
        captureGen capGen: Int
    ) {
        partialTask?.cancel()
        guard activeProvider.isOnDeviceLocal, let modelId = activeProvider.modelId else { return }
        partialTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.generation == gen && self.captureGeneration == capGen {
                await self.sleepFor(nanoseconds: InlineDictationRules.livePartialIntervalNs)
                guard !Task.isCancelled,
                      self.generation == gen,
                      self.captureGeneration == capGen,
                      case .recording = self.phase,
                      !self.partialInFlight else { continue }

                let snapshot = self.currentPcmSnapshot()
                guard snapshot.count >= InlineDictationRules.livePartialMinAudioBytes,
                      snapshot.count - self.lastPartialByteCount >= InlineDictationRules.livePartialMinDeltaBytes,
                      snapshot.count <= InlineDictationRules.livePartialMaxAudioBytes,
                      !VoiceCaptureRules.isSilent(pcm16Data: snapshot) else { continue }

                self.partialInFlight = true
                self.lastPartialByteCount = snapshot.count
                let engine = self.resolvedOnDeviceEngine()
                do {
                    let result = try await engine.transcribeAudio(pcm16Data: snapshot, modelId: modelId)
                    self.partialInFlight = false
                    guard self.generation == gen,
                          self.captureGeneration == capGen,
                          case .recording(let mode, let elapsedSec, _) = self.phase else { continue }
                    self.activeBackendSummary = Self.formatBackendLabel(result.backendName)
                    let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if result.verdict != "silent", !trimmed.isEmpty {
                        self.applyLivePartial(trimmed, mode: mode, elapsedSec: elapsedSec)
                    }
                } catch {
                    self.partialInFlight = false
                }
            }
        }
    }

    private func applyLivePartial(_ text: String, mode: InlineDictationRules.Mode, elapsedSec: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let spliced = InlineDictationRules.splice(base: baseText, atUTF16: insertionUTF16, inserted: trimmed)
        livePreviewRange = spliced.insertedRange
        phase = .recording(mode: mode, elapsedSec: elapsedSec, partialText: trimmed)
        onApplyDraft?(spliced.text, spliced.cursorUTF16, spliced.insertedRange)
    }

    private func runFinalTranscription(
        pcmData captured: Data,
        activeProvider: TranscriptionProvider,
        partialFallback: String,
        generation gen: Int,
        autoSend: Bool
    ) async {
        do {
            let finalTextRaw: String
            if activeProvider.isOnDeviceLocal {
                guard let modelId = activeProvider.modelId else { return }
                let reply = try await resolvedOnDeviceEngine().transcribeAudio(pcm16Data: captured, modelId: modelId)
                guard generation == gen, case .transcribing = phase else { return }
                activeBackendSummary = Self.formatBackendLabel(reply.backendName)
                if reply.verdict == "silent" {
                    finalTextRaw = ""
                } else {
                    finalTextRaw = reply.text
                }
            } else {
                guard let (hostId, hostName) = resolveTargetHostIdAndName(), let transport else {
                    guard generation == gen, case .transcribing = phase else { return }
                    restoreSnapshot()
                    phase = .error("Not connected to Mac host.")
                    return
                }
                let reply: TranscribeAudioReply
                if captured.count <= VoiceCaptureRules.maxChunkBytes {
                    reply = try await transport.transcribeAudio(
                        deviceId: hostId,
                        takeId: nil,
                        audioBase64: captured.base64EncodedString(),
                        format: "pcm_s16le",
                        sampleRate: VoiceCaptureRules.sampleRate,
                        modelId: activeProvider.modelId
                    )
                } else {
                    let takeId = "ios-\(UUID().uuidString.lowercased())"
                    let slices = VoiceCaptureRules.chunks(for: captured)
                    for (seq, slice) in slices.enumerated() {
                        guard generation == gen, case .transcribing = phase else { return }
                        try await transport.stageAudioChunk(
                            deviceId: hostId,
                            takeId: takeId,
                            seq: seq,
                            audioBase64: slice.base64EncodedString()
                        )
                    }
                    guard generation == gen, case .transcribing = phase else { return }
                    reply = try await transport.transcribeAudio(
                        deviceId: hostId,
                        takeId: takeId,
                        audioBase64: nil,
                        format: "pcm_s16le",
                        sampleRate: VoiceCaptureRules.sampleRate,
                        modelId: activeProvider.modelId
                    )
                }
                guard generation == gen, case .transcribing = phase else { return }
                _ = hostName
                finalTextRaw = reply.verdict == "silent" ? "" : reply.text
            }

            let rawFinal = finalTextRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawFinal.isEmpty else {
                if !partialFallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let spliced = InlineDictationRules.splice(base: baseText, atUTF16: insertionUTF16, inserted: partialFallback)
                    livePreviewRange = nil
                    hasSnapshot = false
                    phase = .idle
                    onApplyDraft?(spliced.text, spliced.cursorUTF16, nil)
                    if autoSend {
                        onAutoSendAfterFinalize?()
                    }
                    return
                }
                restoreSnapshot()
                showTransientNotice("Didn't catch anything.")
                phase = .idle
                return
            }

            let finalText = await applySharedFormattingAndTranslationIfEnabled(rawFinal)
            guard generation == gen, case .transcribing = phase else { return }
            let spliced = InlineDictationRules.splice(base: baseText, atUTF16: insertionUTF16, inserted: finalText)
            livePreviewRange = nil
            hasSnapshot = false
            phase = .idle
            onApplyDraft?(spliced.text, spliced.cursorUTF16, nil)
            playSuccessHaptic()

            if activeProvider == .localCohere2B {
                scheduleIdleUnload2B()
            }
            if autoSend {
                onAutoSendAfterFinalize?()
            }
        } catch {
            guard generation == gen, case .transcribing = phase else { return }
            restoreSnapshot()
            if activeProvider.isOnDeviceLocal {
                phase = .error(describeUserFacingError(error))
            } else {
                let hostName = activeHostName ?? "Mac"
                phase = .error(VoiceTranscriptionRules.failureMessage(error, deviceName: hostName, provider: activeProvider))
            }
        }
    }

    private func scheduleIdleUnload2B() {
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.sleepFor(nanoseconds: InlineDictationRules.idleUnload2BDelayNs)
            guard !Task.isCancelled, !self.isActive, self.provider == .localCohere2B else { return }
            self.resolvedOnDeviceEngine().unloadModel()
        }
    }

    private func applySharedFormattingSyncIfEnabled(
        _ raw: String,
        settings: KeyboardDictationSettings
    ) -> String {
        guard !settings.replacements.isEmpty || settings.lowercase || settings.stripFinalPeriod else {
            return raw
        }
        let formatted = DictationTextFormatter.formatForInsertion(
            raw: raw,
            settings: settings,
            beforeCursor: nil,
            appendSmartLeadingSpace: false
        )
        return formatted.isEmpty ? raw : formatted
    }

    private func applySharedFormattingAndTranslationIfEnabled(_ raw: String) async -> String {
        let settings = KeyboardBridge.shared.settings
        guard settings.translateEnabled || !settings.replacements.isEmpty || settings.lowercase || settings.stripFinalPeriod else {
            return raw
        }
        let rules = DictationTextFormatter.parseReplacements(settings.replacements)
        let tidied = DictationTextFormatter.tidy(raw)
        var working = DictationTextFormatter.applyReplacements(tidied.isEmpty ? raw : tidied, rules: rules)
        if settings.translateEnabled {
            switch await DictationTranslation.translateIfInstalled(working, targetCode: settings.translateTargetCode) {
            case .translated(let out):
                working = out
            case .unchanged, .packNotInstalled, .failed:
                break
            }
        }
        let out = DictationTextFormatter.formatForInsertion(
            raw: working,
            settings: settings,
            beforeCursor: nil,
            appendSmartLeadingSpace: false
        )
        return out.isEmpty ? raw : out
    }

    private func appendCapturedPcm(_ chunk: Data, level: Double, captureGen capGen: Int) {
        guard isCapturingPcm, captureGeneration == capGen, case .recording = phase else { return }
        pushSampleLevel(level)
        let remaining = max(0, VoiceCaptureRules.maxAudioBytes - pcmData.count)
        if remaining > 0 {
            let slice = chunk.count > remaining ? chunk.prefix(remaining) : chunk
            pcmData.append(slice)
        }
        if pcmData.count >= VoiceCaptureRules.maxAudioBytes {
            finishRecording(autoSend: false)
        }
    }

    private func currentPcmSnapshot() -> Data {
        if let peekPcmCaptureOverride {
            return peekPcmCaptureOverride()
        }
        return pcmData
    }

    private func stopAndDrainPcmCapture() -> Data {
        teardownCapture()
        if let stopPcmCaptureOverride {
            return stopPcmCaptureOverride()
        }
        let captured = pcmData
        pcmData.removeAll(keepingCapacity: false)
        return captured
    }

    private func teardownCapture() {
        isCapturingPcm = false
        timerTask?.cancel()
        timerTask = nil
        partialTask?.cancel()
        partialTask = nil
        partialInFlight = false
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
    }

    private func deactivateAudioSessionIfNeeded() {
        guard let token = activeAudioSessionToken else { return }
        activeAudioSessionToken = nil
        VoiceAudioSessionCoordinator.shared.deactivateAsync(token: token)
    }

    private func restoreSnapshot() {
        livePreviewRange = nil
        guard hasSnapshot else { return }
        let text = baseText
        let cursor = insertionUTF16
        hasSnapshot = false
        onApplyDraft?(text, cursor, nil)
    }

    private func showTransientNotice(_ message: String) {
        notice = message
        noticeDismissTask?.cancel()
        noticeDismissTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.sleepFor(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled, self.notice == message else { return }
            self.notice = nil
        }
    }

    private func resetLevels() {
        audioLevel = 0
        audioLevels = Array(repeating: 0, count: InlineDictationRules.waveformBarCount)
    }

    private func playSuccessHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func resolvedProviderRaw() -> String? {
        Self.providerRaw(using: loadProviderRaw)
    }

    private static func providerRaw(using loadProviderRaw: (() -> String?)?) -> String? {
        if let loadProviderRaw {
            return loadProviderRaw()
        }
        return UserDefaults.standard.string(forKey: TranscriptionProvider.storageKey)
    }

    private func saveProvider(_ value: TranscriptionProvider) {
        if let saveProviderRaw {
            saveProviderRaw(value.rawValue)
        } else {
            UserDefaults.standard.set(value.rawValue, forKey: TranscriptionProvider.storageKey)
        }
    }

    private func resolvedOnDeviceEngine() -> any OnDeviceDictationEngine {
        onDeviceEngineOverride ?? OnDeviceCohereManager.shared
    }

    private func deviceName(for deviceId: String) -> String {
        devices.first(where: { $0.id == deviceId })?.name ?? deviceId
    }

    private func resolveTargetHostIdAndName() -> (String, String)? {
        if let activeHostId {
            return (activeHostId, activeHostName ?? deviceName(for: activeHostId))
        }
        let selection = VoiceTranscriptionRules.selectHost(
            chatHostId: chatHostId,
            devices: devices,
            online: deviceOnline
        )
        guard let deviceId = selection.deviceId else { return nil }
        return (deviceId, deviceName(for: deviceId))
    }

    private func requestMicPermissionOnly() async -> Bool {
        awaitingMicPermissionDepth += 1
        defer { awaitingMicPermissionDepth -= 1 }
        if let requestMicPermissionOverride {
            return await requestMicPermissionOverride()
        }
        return await AVAudioApplication.requestRecordPermission()
    }

    private func requestAppleSpeechPermissions() async -> Bool {
        awaitingMicPermissionDepth += 1
        defer { awaitingMicPermissionDepth -= 1 }
        let speechStatus = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else { return false }
        return await requestMicPermissionOnly()
    }

    private func sleepFor(nanoseconds: UInt64) async {
        if let sleepOverride {
            await sleepOverride(nanoseconds)
        } else {
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
    }

    private static func formatBackendLabel(_ raw: String) -> String {
        switch raw {
        case "metal4+mpp", "metal4+mpp-hybrid": return "Metal 4 + MPP"
        case "metal4": return "Metal 4"
        case "metal3+mpp", "metal3+mpp-hybrid": return "Metal 3 + MPP"
        case "metal3": return "Metal 3"
        default: return raw
        }
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    nonisolated private static func normalizedRMS(buffer: AVAudioPCMBuffer) -> Double {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<count {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(count))
        let db = 20 * log10(max(rms, 0.000_01))
        return Double(min(max((db + 50) / 45, 0), 1))
    }
}

private final class InlinePcmConverter: @unchecked Sendable {
    let converter: AVAudioConverter
    let targetFormat: AVAudioFormat

    init?(from sourceFormat: AVAudioFormat) {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(VoiceCaptureRules.sampleRate),
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: sourceFormat, to: target) else {
            return nil
        }
        self.targetFormat = target
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        let ratio = targetFormat.sampleRate / max(buffer.format.sampleRate, 1)
        let outCapacity = AVAudioFrameCount(max(ceil(Double(buffer.frameLength) * ratio) + 16, 16))
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return nil
        }
        nonisolated(unsafe) var provided = false
        nonisolated(unsafe) let inputBuffer = buffer
        var err: NSError?
        let status = converter.convert(to: outBuf, error: &err) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return inputBuffer
        }
        guard status != .error, err == nil, let ch = outBuf.int16ChannelData?[0] else {
            return nil
        }
        let byteCount = Int(outBuf.frameLength) * 2
        guard byteCount > 0 else { return nil }
        return Data(bytes: ch, count: byteCount)
    }
}
