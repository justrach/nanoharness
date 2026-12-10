// Hands-free Session Voice Mode: live speech recognition (`SFSpeechRecognizer` +
// `AVAudioEngine`), silence endpointing into `SessionStore.sendRun`, optional
// `AVSpeechSynthesizer` spoken assistant replies, and Live Activity voice state.

import AVFoundation
import Foundation
import Observation
import Speech

enum SessionVoiceRules {
    enum Phase: Equatable, Sendable {
        case idle
        case requestingPermission
        case needsDownload(hostId: String, hostName: String, totalBytes: UInt64)
        case downloading(hostId: String, hostName: String, partBytes: UInt64, totalBytes: UInt64)
        case listening(transcript: String)
        case transcribing
        case processing(prompt: String)
        case speaking(reply: String)
        case muted
        case error(String)
    }

    static let defaultSilenceThresholdMs: Int64 = 1_400

    static func liveActivityState(
        for phase: Phase,
        runLive: Bool
    ) -> SessionActivityAttributes.ContentState.VoiceState? {
        switch phase {
        case .idle, .requestingPermission, .needsDownload, .downloading, .error:
            return nil
        case .muted:
            return .muted
        case .speaking:
            return .speaking
        case .transcribing, .processing:
            return .processing
        case .listening:
            return runLive ? .processing : .listening
        }
    }

    static func shouldAutoSend(
        transcript: String,
        silenceElapsedMs: Int64,
        thresholdMs: Int64 = defaultSilenceThresholdMs
    ) -> Bool {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return silenceElapsedMs >= thresholdMs
    }

    /// Convert settled assistant markdown into clean spoken prose for `AVSpeechSynthesizer`,
    /// replacing fenced code blocks with a brief spoken cue.
    static func cleanForSpeech(_ markdown: String) -> String {
        var result = ""
        var inFence = false
        for rawLine in markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inFence {
                    result += " Code block omitted. "
                }
                inFence.toggle()
                continue
            }
            if inFence { continue }
            var line = trimmed
            while line.hasPrefix("#") { line.removeFirst() }
            line = line
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !line.isEmpty {
                if !result.isEmpty && !result.hasSuffix(" ") { result += " " }
                result += line
            }
        }
        let collapsed = result
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.count > 900 ? String(collapsed.prefix(899)) + "…" : collapsed
    }

    /// Find the newest settled assistant reply strictly after `afterEntryId` (or the latest settled
    /// assistant reply if `afterEntryId` is nil and `allowInitial` is true).
    static func extractSpeakableReply(
        from entries: [MessageEntry],
        afterEntryId: String?
    ) -> (entryId: String, text: String)? {
        let slice: ArraySlice<MessageEntry>
        if let afterEntryId {
            guard let ix = entries.lastIndex(where: { $0.id == afterEntryId }) else { return nil }
            let nextIx = entries.index(after: ix)
            guard nextIx < entries.endIndex else { return nil }
            slice = entries[nextIx...]
        } else {
            return nil
        }
        for entry in slice.reversed() where entry.role == .assistant && entry.status == .complete {
            let joined = entry.parts.compactMap { part -> String? in
                if case .text(_, let text) = part, !text.isEmpty { return text }
                return nil
            }.joined(separator: "\n")
            let spoken = cleanForSpeech(joined)
            if !spoken.isEmpty {
                return (entry.id, spoken)
            }
        }
        return nil
    }
}

@MainActor
@Observable
final class SessionVoiceRegistry {
    static let shared = SessionVoiceRegistry()

    private(set) var states: [String: SessionActivityAttributes.ContentState.VoiceState] = [:]
    private(set) var details: [String: String] = [:]

    func update(
        chatId: String,
        state: SessionActivityAttributes.ContentState.VoiceState?,
        detail: String?
    ) {
        if let state {
            states[chatId] = state
            if let detail, !detail.isEmpty {
                details[chatId] = detail
            } else {
                details.removeValue(forKey: chatId)
            }
        } else {
            states.removeValue(forKey: chatId)
            details.removeValue(forKey: chatId)
        }
    }

    func activeVoiceState(for chatId: String) -> SessionActivityAttributes.ContentState.VoiceState? {
        states[chatId]
    }

    func detailOverride(for chatId: String) -> String? {
        details[chatId]
    }
}

@MainActor
@Observable
final class SessionVoiceManager: NSObject, AVSpeechSynthesizerDelegate {
    static let localDeviceHostId = "this-device"
    static let localDeviceHostName = "this device"

    private(set) var phase: SessionVoiceRules.Phase = .idle
    private(set) var audioLevel: Double = 0
    var autoSpeakReplies: Bool = true
    private(set) var lastSpokenEntryId: String?
    private(set) var provider: TranscriptionProvider = .appleSpeech
    private(set) var notice: String?
    private(set) var activeHostName: String?
    private(set) var activeBackendSummary: String?
    private(set) var isStartingDownload = false

    private let chatId: String
    private let demoMode: Bool
    private var onSendPrompt: ((String) -> Void)?
    private var runLive = false

    @ObservationIgnored private var transport: (any DesktopDictationTransport)?
    @ObservationIgnored private let onDeviceEngineOverride: (any OnDeviceDictationEngine)?
    @ObservationIgnored private var chatHostId: String?
    @ObservationIgnored private var devices: [DeviceRow]
    @ObservationIgnored private var deviceOnline: (String) -> Bool
    @ObservationIgnored private let loadProviderRaw: (() -> String?)?
    @ObservationIgnored private let saveProviderRaw: ((String) -> Void)?
    @ObservationIgnored private let requestMicPermissionOverride: (() async -> Bool)?
    @ObservationIgnored private let startRemoteCaptureOverride: (() throws -> Void)?
    @ObservationIgnored private let stopRemoteCaptureOverride: (() -> Data)?
    @ObservationIgnored private let startAppleSpeechOverride: (() -> Void)?
    @ObservationIgnored private let sleepOverride: (@Sendable (UInt64) async -> Void)?

    @ObservationIgnored private var activeHostId: String?
    @ObservationIgnored private var sessionGeneration: Int = 0
    @ObservationIgnored private var downloadPollGeneration: Int = 0
    @ObservationIgnored private var remoteTakeGeneration: Int = 0
    @ObservationIgnored private var remoteAudioData = Data()
    @ObservationIgnored private var hasRemoteSpeech = false
    @ObservationIgnored private var lastRemoteSpeechMs: Int64 = 0
    @ObservationIgnored private var remoteCaptureStartMs: Int64 = 0
    @ObservationIgnored private var remoteMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var isFinishingRemoteTake = false
    @ObservationIgnored private var isRemoteCapturing = false
    @ObservationIgnored private var audioSessionActive = false

    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private var speechRecognizer = SFSpeechRecognizer()
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    @ObservationIgnored private var lastTranscriptUpdateMs: Int64 = 0

    init(
        chatId: String,
        demoMode: Bool = false,
        transport: (any DesktopDictationTransport)? = nil,
        onDeviceEngine: (any OnDeviceDictationEngine)? = nil,
        chatHostId: String? = nil,
        devices: [DeviceRow] = [],
        deviceOnline: @escaping (String) -> Bool = { _ in false },
        loadProviderRaw: (() -> String?)? = nil,
        saveProviderRaw: ((String) -> Void)? = nil,
        requestMicPermission: (() async -> Bool)? = nil,
        startRemoteCapture: (() throws -> Void)? = nil,
        stopRemoteCapture: (() -> Data)? = nil,
        startAppleSpeech: (() -> Void)? = nil,
        sleep: (@Sendable (UInt64) async -> Void)? = nil
    ) {
        self.chatId = chatId
        self.demoMode = demoMode
        self.transport = transport
        self.onDeviceEngineOverride = onDeviceEngine
        self.chatHostId = chatHostId
        self.devices = devices
        self.deviceOnline = deviceOnline
        self.loadProviderRaw = loadProviderRaw
        self.saveProviderRaw = saveProviderRaw
        self.requestMicPermissionOverride = requestMicPermission
        self.startRemoteCaptureOverride = startRemoteCapture
        self.stopRemoteCaptureOverride = stopRemoteCapture
        self.startAppleSpeechOverride = startAppleSpeech
        self.sleepOverride = sleep
        super.init()
        synthesizer.delegate = self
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

    func start(
        entries: [MessageEntry],
        runLive: Bool,
        onSendPrompt: @escaping (String) -> Void
    ) async {
        self.onSendPrompt = onSendPrompt
        self.runLive = runLive
        self.lastSpokenEntryId = entries.last?.id
        self.sessionGeneration &+= 1
        self.downloadPollGeneration &+= 1
        self.remoteTakeGeneration &+= 1
        self.isFinishingRemoteTake = false
        self.isStartingDownload = false
        self.notice = nil
        self.activeBackendSummary = nil

        if demoMode {
            self.provider = VoiceTranscriptionRules.resolveProvider(storedRaw: resolvedProviderRaw())
            let sample = "Summarize the latest diff in TranscriptView and run the unit tests."
            phase = .listening(transcript: sample)
            audioLevel = 0.64
            syncRegistry(detail: sample)
            return
        }

        let resolved = VoiceTranscriptionRules.resolveProvider(storedRaw: resolvedProviderRaw())
        self.provider = resolved
        await startCurrentProvider()
    }

    /// Starts downloading the active speech model (on this device or on the resolved Mac host) from `.needsDownload`.
    func downloadModelOnHost() async {
        let activeProvider = provider
        guard !demoMode, !isStartingDownload, activeProvider.usesPcmCapture else { return }
        if case .downloading = phase { return }

        if activeProvider.isOnDeviceLocal {
            guard let modelId = activeProvider.modelId else { return }
            isStartingDownload = true
            notice = nil
            downloadPollGeneration &+= 1
            let sessionGen = sessionGeneration
            let pollGen = downloadPollGeneration
            defer {
                if sessionGeneration == sessionGen && downloadPollGeneration == pollGen {
                    isStartingDownload = false
                }
            }
            do {
                let engine = resolvedOnDeviceEngine()
                let status = try await engine.downloadDictationModel(modelId: modelId)
                guard sessionGeneration == sessionGen,
                      downloadPollGeneration == pollGen,
                      provider == activeProvider else { return }
                await handleDownloadStatus(
                    status,
                    for: activeProvider,
                    hostId: Self.localDeviceHostId,
                    hostName: Self.localDeviceHostName,
                    sessionGen: sessionGen,
                    pollGen: pollGen
                )
            } catch {
                guard sessionGeneration == sessionGen,
                      downloadPollGeneration == pollGen,
                      provider == activeProvider else { return }
                phase = .error(describeUserFacingError(error))
                syncRegistry(detail: nil)
            }
            return
        }

        guard let (hostId, hostName) = resolveTargetHostIdAndName() else {
            phase = .error("No Mac is signed in to run \(activeProvider.shortName). Use Apple Speech instead.")
            syncRegistry(detail: nil)
            return
        }
        guard let transport else {
            phase = .error("Not connected to \(hostName).")
            syncRegistry(detail: nil)
            return
        }
        isStartingDownload = true
        notice = nil
        downloadPollGeneration &+= 1
        let sessionGen = sessionGeneration
        let pollGen = downloadPollGeneration
        defer {
            if sessionGeneration == sessionGen && downloadPollGeneration == pollGen {
                isStartingDownload = false
            }
        }

        do {
            let status = try await transport.downloadDictationModel(deviceId: hostId, modelId: activeProvider.modelId)
            guard sessionGeneration == sessionGen,
                  downloadPollGeneration == pollGen,
                  provider == activeProvider else { return }
            await handleDownloadStatus(
                status,
                for: activeProvider,
                hostId: hostId,
                hostName: hostName,
                sessionGen: sessionGen,
                pollGen: pollGen
            )
        } catch {
            guard sessionGeneration == sessionGen,
                  downloadPollGeneration == pollGen,
                  provider == activeProvider else { return }
            phase = .error(VoiceTranscriptionRules.failureMessage(error, deviceName: hostName, provider: activeProvider))
            syncRegistry(detail: nil)
        }
    }

    /// Cancels an active speech model download (on this device or on the Mac host).
    func cancelHostDownload() async {
        downloadPollGeneration &+= 1
        isStartingDownload = false
        let sessionGen = sessionGeneration
        let activeProvider = provider
        guard !demoMode, activeProvider.usesPcmCapture else { return }
        if activeProvider.isOnDeviceLocal {
            guard let modelId = activeProvider.modelId else { return }
            notice = nil
            let status = await resolvedOnDeviceEngine().cancelDictationDownload(modelId: modelId)
            guard sessionGeneration == sessionGen, provider == activeProvider else { return }
            let total = status.totalBytes > 0 ? status.totalBytes : activeProvider.defaultBytes
            phase = .needsDownload(hostId: Self.localDeviceHostId, hostName: Self.localDeviceHostName, totalBytes: total)
            syncRegistry(detail: nil)
            return
        }
        guard let (hostId, hostName) = resolveTargetHostIdAndName(),
              let transport else {
            return
        }
        notice = nil
        do {
            let status = try await transport.cancelDictationDownload(deviceId: hostId, modelId: activeProvider.modelId)
            guard sessionGeneration == sessionGen, provider == activeProvider else { return }
            let total = status.totalBytes > 0 ? status.totalBytes : activeProvider.defaultBytes
            phase = .needsDownload(hostId: hostId, hostName: hostName, totalBytes: total)
            syncRegistry(detail: nil)
        } catch {
            guard sessionGeneration == sessionGen, provider == activeProvider else { return }
            phase = .error(VoiceTranscriptionRules.failureMessage(error, deviceName: hostName, provider: activeProvider))
            syncRegistry(detail: nil)
        }
    }

    /// Explicitly switches transcription provider (e.g. `.appleSpeech` or `.desktopParakeet`).
    func switchProvider(_ next: TranscriptionProvider) async {
        sessionGeneration &+= 1
        downloadPollGeneration &+= 1
        remoteTakeGeneration &+= 1
        isFinishingRemoteTake = false
        isStartingDownload = false
        teardownCapture()
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        notice = nil
        activeBackendSummary = nil
        provider = next
        saveProvider(next)
        if demoMode {
            phase = .listening(transcript: "")
            audioLevel = 0.45
            syncRegistry(detail: nil)
            return
        }
        await startCurrentProvider()
    }

    /// Ends the current PCM capture take and transcribes it on-device or through the Mac host.
    func finishRemoteTake() async {
        let activeProvider = provider
        guard activeProvider.usesPcmCapture, !isFinishingRemoteTake else { return }
        isFinishingRemoteTake = true
        let sessionGen = sessionGeneration
        let takeGen = remoteTakeGeneration
        defer {
            if sessionGeneration == sessionGen && remoteTakeGeneration == takeGen {
                isFinishingRemoteTake = false
            }
        }

        let pcm = stopRemoteCaptureBuffer()
        guard sessionGeneration == sessionGen,
              remoteTakeGeneration == takeGen,
              provider == activeProvider else { return }

        // Bound PCM16 length cleanly and ensure even byte count.
        let cappedCount = min(pcm.count, VoiceCaptureRules.maxAudioBytes) & ~1
        let trimmedPcm = cappedCount < pcm.count ? pcm.prefix(cappedCount) : pcm

        if trimmedPcm.count < VoiceCaptureRules.minTakeSamples * 2 {
            notice = "Didn't catch anything."
            beginRemoteListening()
            return
        }

        if activeProvider.isOnDeviceLocal {
            let pcmData = Data(trimmedPcm)
            if VoiceCaptureRules.isSilent(pcm16Data: pcmData) {
                notice = "Didn't catch anything."
                beginRemoteListening()
                return
            }
            guard let modelId = activeProvider.modelId else { return }
            phase = .transcribing
            audioLevel = 0
            syncRegistry(detail: "Transcribing…")
            do {
                let engine = resolvedOnDeviceEngine()
                let reply = try await engine.transcribeAudio(pcm16Data: pcmData, modelId: modelId)
                guard sessionGeneration == sessionGen,
                      remoteTakeGeneration == takeGen,
                      provider == activeProvider else { return }
                activeBackendSummary = Self.formatBackendLabel(reply.backendName)
                let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if reply.verdict == "silent" || text.isEmpty {
                    notice = "Didn't catch anything."
                    beginRemoteListening()
                    return
                }
                notice = nil
                phase = .processing(prompt: text)
                syncRegistry(detail: text)
                onSendPrompt?(text)
            } catch {
                guard sessionGeneration == sessionGen,
                      remoteTakeGeneration == takeGen,
                      provider == activeProvider else { return }
                phase = .error(describeUserFacingError(error))
                syncRegistry(detail: nil)
            }
            return
        }

        guard let (hostId, hostName) = resolveTargetHostIdAndName() else {
            phase = .error("No Mac is signed in to run \(activeProvider.shortName). Use Apple Speech instead.")
            syncRegistry(detail: nil)
            return
        }
        guard let transport else {
            phase = .error("Not connected to \(hostName).")
            syncRegistry(detail: nil)
            return
        }

        phase = .transcribing
        audioLevel = 0
        syncRegistry(detail: "Transcribing…")

        do {
            let reply: TranscribeAudioReply
            if trimmedPcm.count <= VoiceCaptureRules.maxChunkBytes {
                reply = try await transport.transcribeAudio(
                    deviceId: hostId,
                    takeId: nil,
                    audioBase64: trimmedPcm.base64EncodedString(),
                    format: "pcm_s16le",
                    sampleRate: VoiceCaptureRules.sampleRate,
                    modelId: activeProvider.modelId
                )
            } else {
                let takeId = "ios-\(UUID().uuidString.lowercased())"
                let slices = VoiceCaptureRules.chunks(for: Data(trimmedPcm))
                for (seq, slice) in slices.enumerated() {
                    guard sessionGeneration == sessionGen,
                          remoteTakeGeneration == takeGen,
                          provider == activeProvider else { return }
                    try await transport.stageAudioChunk(
                        deviceId: hostId,
                        takeId: takeId,
                        seq: seq,
                        audioBase64: slice.base64EncodedString()
                    )
                }
                guard sessionGeneration == sessionGen,
                      remoteTakeGeneration == takeGen,
                      provider == activeProvider else { return }
                reply = try await transport.transcribeAudio(
                    deviceId: hostId,
                    takeId: takeId,
                    audioBase64: nil,
                    format: "pcm_s16le",
                    sampleRate: VoiceCaptureRules.sampleRate,
                    modelId: activeProvider.modelId
                )
            }

            guard sessionGeneration == sessionGen,
                  remoteTakeGeneration == takeGen,
                  provider == activeProvider else { return }

            let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if reply.verdict == "silent" || text.isEmpty {
                notice = "Didn't catch anything."
                beginRemoteListening()
                return
            }

            notice = nil
            phase = .processing(prompt: text)
            syncRegistry(detail: text)
            onSendPrompt?(text)
        } catch {
            guard sessionGeneration == sessionGen,
                  remoteTakeGeneration == takeGen,
                  provider == activeProvider else { return }
            phase = .error(VoiceTranscriptionRules.failureMessage(error, deviceName: hostName, provider: activeProvider))
            syncRegistry(detail: nil)
        }
    }

    func observeSession(entries: [MessageEntry], runLive: Bool) {
        self.runLive = runLive
        if case .processing = phase, !runLive {
            if autoSpeakReplies,
               let reply = SessionVoiceRules.extractSpeakableReply(
                   from: entries,
                   afterEntryId: lastSpokenEntryId
               ) {
                lastSpokenEntryId = reply.entryId
                speak(reply.text)
                return
            }
            lastSpokenEntryId = entries.last?.id
            if !demoMode {
                resumeListening()
            } else {
                phase = .listening(transcript: "")
                syncRegistry(detail: nil)
            }
            return
        }
        syncRegistry(detail: currentTranscript)
    }

    var currentTranscript: String? {
        switch phase {
        case .listening(let text) where !text.isEmpty: return text
        case .processing(let prompt): return prompt
        case .speaking(let reply): return reply
        default: return nil
        }
    }

    func toggleMute() {
        switch phase {
        case .muted:
            if demoMode {
                phase = .listening(transcript: "")
                audioLevel = 0.45
                syncRegistry(detail: nil)
            } else {
                resumeListening()
            }
        default:
            remoteTakeGeneration &+= 1
            isFinishingRemoteTake = false
            teardownCapture()
            if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
            audioLevel = 0
            phase = .muted
            syncRegistry(detail: "Voice muted")
        }
    }

    func sendCurrentTranscriptNow() {
        guard case .listening(let text) = phase else { return }
        if provider.usesPcmCapture {
            Task { @MainActor [weak self] in
                await self?.finishRemoteTake()
            }
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        teardownCapture()
        audioLevel = 0
        phase = .processing(prompt: trimmed)
        syncRegistry(detail: trimmed)
        onSendPrompt?(trimmed)
    }

    /// The chat refused the prompt just sent (#379): stop listening and say why,
    /// instead of waiting in `.processing` for a reply that will never come.
    func promptRefused(_ reason: String) {
        remoteTakeGeneration &+= 1
        isFinishingRemoteTake = false
        teardownCapture()
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        audioLevel = 0
        phase = .error(reason)
        syncRegistry(detail: nil)
    }

    func interruptSpeech() {
        guard synthesizer.isSpeaking || ({ if case .speaking = phase { return true }; return false }()) else {
            return
        }
        synthesizer.stopSpeaking(at: .immediate)
        if demoMode {
            phase = .listening(transcript: "")
            syncRegistry(detail: nil)
        } else {
            resumeListening()
        }
    }

    func stop() {
        sessionGeneration &+= 1
        downloadPollGeneration &+= 1
        remoteTakeGeneration &+= 1
        isFinishingRemoteTake = false
        isStartingDownload = false
        teardownCapture()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        if audioSessionActive {
            audioSessionActive = false
            DispatchQueue.global(qos: .utility).async {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        audioLevel = 0
        phase = .idle
        if provider == .localCohere2B {
            resolvedOnDeviceEngine().unloadModel()
        }
        SessionVoiceRegistry.shared.update(chatId: chatId, state: nil, detail: nil)
    }

    // MARK: - Private Audio / Speech Pipeline

    private func resolvedProviderRaw() -> String? {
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

    private func resolvedOnDeviceEngine() -> any OnDeviceDictationEngine {
        onDeviceEngineOverride ?? OnDeviceCohereManager.shared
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

    private func startCurrentProvider() async {
        switch provider {
        case .desktopParakeet, .desktopCohere, .desktopCohere2B:
            await startDesktopDictation(for: provider)
        case .localCohere, .localCohere2B:
            await startOnDeviceDictation(for: provider)
        case .appleSpeech:
            await startAppleSpeech()
        }
    }

    private func resumeListening() {
        switch provider {
        case .desktopParakeet, .desktopCohere, .desktopCohere2B, .localCohere, .localCohere2B:
            beginRemoteListening()
        case .appleSpeech:
            beginListening()
        }
    }

    private func startOnDeviceDictation(for activeProvider: TranscriptionProvider) async {
        let sessionGen = sessionGeneration
        let pollGen = downloadPollGeneration
        activeHostId = nil
        activeHostName = nil

        phase = .requestingPermission
        let micGranted = await requestMicPermissionOnly()
        guard sessionGeneration == sessionGen, provider == activeProvider else { return }
        guard micGranted else {
            phase = .error("Enable Microphone access in Settings to use voice mode.")
            syncRegistry(detail: nil)
            return
        }

        guard let modelId = activeProvider.modelId else { return }
        let engine = resolvedOnDeviceEngine()
        let status = engine.dictationStatus(modelId: modelId)
        await handleDownloadStatus(
            status,
            for: activeProvider,
            hostId: Self.localDeviceHostId,
            hostName: Self.localDeviceHostName,
            sessionGen: sessionGen,
            pollGen: pollGen
        )
    }

    private func startAppleSpeech() async {
        let sessionGen = sessionGeneration
        if startAppleSpeechOverride == nil {
            phase = .requestingPermission
            let granted = await requestPermissions()
            guard sessionGeneration == sessionGen, provider == .appleSpeech else { return }
            guard granted else {
                phase = .error("Microphone and Speech Recognition access are required for Voice Mode.")
                syncRegistry(detail: nil)
                return
            }
        }
        guard sessionGeneration == sessionGen, provider == .appleSpeech else { return }
        beginListening()
    }

    private func startDesktopDictation(for activeProvider: TranscriptionProvider) async {
        let sessionGen = sessionGeneration
        let pollGen = downloadPollGeneration
        let selection = VoiceTranscriptionRules.selectHost(
            chatHostId: chatHostId,
            devices: devices,
            online: deviceOnline
        )
        switch selection.status {
        case .noMacHost:
            activeHostId = nil
            activeHostName = nil
            phase = .error("No Mac is signed in to run \(activeProvider.shortName). Use Apple Speech instead.")
            syncRegistry(detail: nil)
            return
        case .offlineHost:
            let hostId = selection.deviceId ?? ""
            let name = deviceName(for: hostId)
            activeHostId = hostId
            activeHostName = name
            phase = .error("\(name) is offline. Wake it to transcribe with \(activeProvider.shortName), or switch to Apple Speech.")
            syncRegistry(detail: nil)
            return
        case .readyHost:
            break
        }

        let hostId = selection.deviceId ?? ""
        let hostName = deviceName(for: hostId)
        activeHostId = hostId
        activeHostName = hostName

        guard let transport else {
            phase = .error("Not connected to \(hostName).")
            syncRegistry(detail: nil)
            return
        }

        phase = .requestingPermission
        let micGranted = await requestMicPermissionOnly()
        guard sessionGeneration == sessionGen, provider == activeProvider else { return }
        guard micGranted else {
            phase = .error("Enable Microphone access in Settings to use voice mode.")
            syncRegistry(detail: nil)
            return
        }

        do {
            let status = try await transport.dictationStatus(deviceId: hostId, modelId: activeProvider.modelId)
            guard sessionGeneration == sessionGen,
                  downloadPollGeneration == pollGen,
                  provider == activeProvider else { return }
            await handleDownloadStatus(
                status,
                for: activeProvider,
                hostId: hostId,
                hostName: hostName,
                sessionGen: sessionGen,
                pollGen: pollGen
            )
        } catch {
            guard sessionGeneration == sessionGen,
                  downloadPollGeneration == pollGen,
                  provider == activeProvider else { return }
            phase = .error(VoiceTranscriptionRules.failureMessage(error, deviceName: hostName, provider: activeProvider))
            syncRegistry(detail: nil)
        }
    }

    private func handleDownloadStatus(
        _ status: HostDictationStatus,
        for activeProvider: TranscriptionProvider,
        hostId: String,
        hostName: String,
        sessionGen: Int,
        pollGen: Int
    ) async {
        guard sessionGeneration == sessionGen,
              downloadPollGeneration == pollGen,
              provider == activeProvider else { return }
        let total = status.totalBytes > 0 ? status.totalBytes : activeProvider.defaultBytes
        switch VoiceTranscriptionRules.hostAction(status: status) {
        case .unsupported:
            if activeProvider.isOnDeviceLocal {
                phase = .error("\(activeProvider.shortName) requires Metal support on this device. Switch to Apple Speech.")
            } else if !status.platformSupported {
                phase = .error("\(activeProvider.shortName) requires an Apple Silicon Mac (\(hostName) doesn't support it). Switch to Apple Speech.")
            } else {
                phase = .error("\(activeProvider.shortName) worker isn't available on \(hostName). Update Harness on \(hostName) or switch to Apple Speech.")
            }
            syncRegistry(detail: nil)
        case .needsDownload:
            if let failure = status.failure, !failure.isEmpty {
                phase = .error(failure)
            } else {
                phase = .needsDownload(hostId: hostId, hostName: hostName, totalBytes: total)
            }
            syncRegistry(detail: nil)
        case .waitDownload:
            phase = .downloading(
                hostId: hostId,
                hostName: hostName,
                partBytes: status.partBytes,
                totalBytes: total
            )
            syncRegistry(detail: nil)
            await pollDownloadUntilReady(
                for: activeProvider,
                hostId: hostId,
                hostName: hostName,
                sessionGen: sessionGen,
                pollGen: pollGen
            )
        case .listen:
            beginRemoteListening()
        }
    }

    private func pollDownloadUntilReady(
        for activeProvider: TranscriptionProvider,
        hostId: String,
        hostName: String,
        sessionGen: Int,
        pollGen: Int
    ) async {
        if !activeProvider.isOnDeviceLocal && transport == nil { return }
        while !Task.isCancelled && sessionGeneration == sessionGen && downloadPollGeneration == pollGen && provider == activeProvider {
            if let sleepOverride {
                await sleepOverride(500_000_000)
            } else {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard !Task.isCancelled,
                  sessionGeneration == sessionGen,
                  downloadPollGeneration == pollGen,
                  provider == activeProvider else { return }
            do {
                let status: HostDictationStatus
                if activeProvider.isOnDeviceLocal {
                    guard let modelId = activeProvider.modelId else { return }
                    status = resolvedOnDeviceEngine().dictationStatus(modelId: modelId)
                } else {
                    guard let transport else { return }
                    status = try await transport.dictationStatus(deviceId: hostId, modelId: activeProvider.modelId)
                }
                guard !Task.isCancelled,
                      sessionGeneration == sessionGen,
                      downloadPollGeneration == pollGen,
                      provider == activeProvider else { return }
                let total = status.totalBytes > 0 ? status.totalBytes : activeProvider.defaultBytes
                switch VoiceTranscriptionRules.hostAction(status: status) {
                case .waitDownload:
                    phase = .downloading(
                        hostId: hostId,
                        hostName: hostName,
                        partBytes: status.partBytes,
                        totalBytes: total
                    )
                    syncRegistry(detail: nil)
                case .listen:
                    beginRemoteListening()
                    return
                case .needsDownload:
                    if let failure = status.failure, !failure.isEmpty {
                        phase = .error(failure)
                    } else {
                        phase = .needsDownload(hostId: hostId, hostName: hostName, totalBytes: total)
                    }
                    syncRegistry(detail: nil)
                    return
                case .unsupported:
                    if activeProvider.isOnDeviceLocal {
                        phase = .error("\(activeProvider.shortName) requires Metal support on this device. Switch to Apple Speech.")
                    } else {
                        phase = .error("\(activeProvider.shortName) requires an Apple Silicon Mac (\(hostName) doesn't support it). Switch to Apple Speech.")
                    }
                    syncRegistry(detail: nil)
                    return
                }
            } catch {
                guard !Task.isCancelled,
                      sessionGeneration == sessionGen,
                      downloadPollGeneration == pollGen,
                      provider == activeProvider else { return }
                phase = .error(VoiceTranscriptionRules.failureMessage(error, deviceName: hostName, provider: activeProvider))
                syncRegistry(detail: nil)
                return
            }
        }
    }

    private func requestMicPermissionOnly() async -> Bool {
        if let requestMicPermissionOverride {
            return await requestMicPermissionOverride()
        }
        return await AVAudioApplication.requestRecordPermission()
    }

    private func syncRegistry(detail: String?) {
        let mapped = SessionVoiceRules.liveActivityState(for: phase, runLive: runLive)
        SessionVoiceRegistry.shared.update(chatId: chatId, state: mapped, detail: detail)
    }

    private func requestPermissions() async -> Bool {
        let speechStatus = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        guard speechStatus == .authorized else { return false }
        return await requestMicPermissionOnly()
    }

    private func beginRemoteListening() {
        remoteTakeGeneration &+= 1
        isFinishingRemoteTake = false
        teardownCapture()
        if let startRemoteCaptureOverride {
            do {
                try startRemoteCaptureOverride()
                isRemoteCapturing = true
                phase = .listening(transcript: "")
                audioLevel = 0
                syncRegistry(detail: "Listening…")
            } catch {
                phase = .error("Could not start microphone capture: \(error.localizedDescription)")
                syncRegistry(detail: nil)
            }
            return
        }

        do {
            let inputNode = audioEngine.inputNode
            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                isRemoteCapturing = false
                phase = .error("No microphone input is available on this device.")
                syncRegistry(detail: nil)
                return
            }
            guard let converterBox = RemotePcmConverter(from: inputFormat) else {
                phase = .error("Could not configure 16 kHz microphone converter.")
                syncRegistry(detail: nil)
                return
            }

            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            audioSessionActive = true

            remoteAudioData = Data()
            hasRemoteSpeech = false
            remoteCaptureStartMs = Self.nowMs()
            lastRemoteSpeechMs = remoteCaptureStartMs
            isRemoteCapturing = true

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
                let level = Self.normalizedRMS(buffer: buffer)
                guard let converted = converterBox.convert(buffer) else { return }
                let hasSpeech = level >= 0.22
                Task { @MainActor [weak self] in
                    self?.appendRemoteAudio(converted, level: level, hasSpeech: hasSpeech)
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            phase = .listening(transcript: "")
            audioLevel = 0
            syncRegistry(detail: "Listening…")
            armRemoteMonitorTimer()
        } catch {
            isRemoteCapturing = false
            phase = .error("Could not start microphone capture: \(error.localizedDescription)")
            syncRegistry(detail: nil)
        }
    }

    private func appendRemoteAudio(_ chunk: Data, level: Double, hasSpeech: Bool) {
        guard isRemoteCapturing else { return }
        audioLevel = level
        let remaining = max(0, VoiceCaptureRules.maxAudioBytes - remoteAudioData.count)
        if remaining > 0 {
            let toAppend = chunk.count > remaining ? chunk.prefix(remaining) : chunk
            remoteAudioData.append(toAppend)
        }
        if hasSpeech {
            hasRemoteSpeech = true
            lastRemoteSpeechMs = Self.nowMs()
            if notice == "Didn't catch anything." {
                notice = nil
            }
        }
        if remoteAudioData.count >= VoiceCaptureRules.maxAudioBytes {
            Task { @MainActor [weak self] in
                await self?.finishRemoteTake()
            }
        }
    }

    private func armRemoteMonitorTimer() {
        remoteMonitorTask?.cancel()
        remoteMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self, !Task.isCancelled, self.isRemoteCapturing else { return }
                let now = Self.nowMs()
                if VoiceCaptureRules.shouldAutoSendRemote(
                    heardSpeech: self.hasRemoteSpeech,
                    silenceElapsedMs: now - self.lastRemoteSpeechMs
                ) {
                    await self.finishRemoteTake()
                    return
                }
                if now - self.remoteCaptureStartMs >= 120_000 {
                    await self.finishRemoteTake()
                    return
                }
            }
        }
    }

    private func stopRemoteCaptureBuffer() -> Data {
        teardownCapture()
        if let stopRemoteCaptureOverride {
            return stopRemoteCaptureOverride()
        }
        let captured = remoteAudioData
        remoteAudioData.removeAll(keepingCapacity: false)
        return captured
    }

    private func beginListening() {
        teardownCapture()
        if let startAppleSpeechOverride {
            startAppleSpeechOverride()
            phase = .listening(transcript: "")
            syncRegistry(detail: "Listening…")
            return
        }
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            phase = .error("Speech recognition is currently unavailable on this device.")
            syncRegistry(detail: nil)
            return
        }

        do {
            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                phase = .error("No microphone input is available on this device.")
                syncRegistry(detail: nil)
                return
            }

            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            audioSessionActive = true

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            self.recognitionRequest = request

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                let level = Self.normalizedRMS(buffer: buffer)
                Task { @MainActor [weak self] in
                    self?.audioLevel = level
                }
            }

            audioEngine.prepare()
            try audioEngine.start()
            phase = .listening(transcript: "")
            syncRegistry(detail: "Listening…")

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let result {
                        let text = result.bestTranscription.formattedString
                        if case .listening = self.phase {
                            self.phase = .listening(transcript: text)
                            self.lastTranscriptUpdateMs = Int64(Date().timeIntervalSince1970 * 1000)
                            self.syncRegistry(detail: text)
                            self.armSilenceTimer()
                        }
                        if result.isFinal {
                            self.sendCurrentTranscriptNow()
                        }
                    } else if error != nil, case .listening(let partial) = self.phase, !partial.isEmpty {
                        self.sendCurrentTranscriptNow()
                    }
                }
            }
        } catch {
            phase = .error("Could not start microphone capture: \(error.localizedDescription)")
            syncRegistry(detail: nil)
        }
    }

    private func armSilenceTimer() {
        silenceTask?.cancel()
        silenceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(SessionVoiceRules.defaultSilenceThresholdMs) * 1_000_000)
            guard let self, !Task.isCancelled, case .listening(let text) = self.phase else { return }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            if SessionVoiceRules.shouldAutoSend(
                transcript: text,
                silenceElapsedMs: now - self.lastTranscriptUpdateMs
            ) {
                self.sendCurrentTranscriptNow()
            }
        }
    }

    private func speak(_ text: String) {
        phase = .speaking(reply: text)
        audioLevel = 0.52
        syncRegistry(detail: text)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: Locale.current.language.languageCode?.identifier ?? "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if case .speaking = self.phase {
                if self.demoMode {
                    self.phase = .listening(transcript: "")
                    self.syncRegistry(detail: nil)
                } else {
                    self.resumeListening()
                }
            }
        }
    }

    private func teardownCapture() {
        isRemoteCapturing = false
        remoteMonitorTask?.cancel()
        remoteMonitorTask = nil
        silenceTask?.cancel()
        silenceTask = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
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

private final class RemotePcmConverter: @unchecked Sendable {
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
        var error: NSError?
        var supplied = false
        converter.convert(to: outBuf, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }
        if error != nil || outBuf.frameLength == 0 {
            return nil
        }
        guard let ptr = outBuf.int16ChannelData?[0] else { return nil }
        return Data(bytes: ptr, count: Int(outBuf.frameLength) * 2)
    }
}
