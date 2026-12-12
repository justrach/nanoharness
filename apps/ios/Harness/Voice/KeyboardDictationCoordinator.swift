import AVFoundation
import CoreMedia
import Foundation
import Observation
import Speech
import UIKit

@MainActor
@Observable
final class KeyboardDictationCoordinator {
    static let shared = KeyboardDictationCoordinator()

    enum CoordinatorPhase: Equatable {
        case idle
        case listening
        case transcribing
        case translating
        case readyWarm
        case error(String)
    }

    private(set) var phase: CoordinatorPhase = .idle
    private(set) var isForegroundDictating = false
    private(set) var activeModelLabel = "Cohere"
    private(set) var liveLevel: Double = 0
    private(set) var statusSubtitle = "Speak now — tap Done to return text to the keyboard."

    @ObservationIgnored private let bridge: KeyboardBridge
    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private var silentKeepaliveNode: AVAudioSourceNode?
    @ObservationIgnored private var pcm16Data = Data()
    @ObservationIgnored private var isCapturing = false
    @ObservationIgnored private var hasInputTap = false
    @ObservationIgnored private var dictationID: UUID?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    @ObservationIgnored private var startToken: UUID?
    @ObservationIgnored private var stopToken: UUID?
    @ObservationIgnored private var cancelToken: UUID?
    @ObservationIgnored private var livePreviewTask: Task<Void, Never>?
    @ObservationIgnored private var livePreviewReadTask: Task<Void, Never>?
    @ObservationIgnored private var livePreviewContinuation: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var livePreviewAnalyzer: SpeechAnalyzer?
    @ObservationIgnored private var livePreviewInputFormat: AVAudioFormat?
    @ObservationIgnored private var livePreviewFormat: AVAudioFormat?
    @ObservationIgnored private var livePreviewConverter: AVAudioConverter?
    @ObservationIgnored private var livePreviewPending: [Data] = []
    @ObservationIgnored private var livePreviewFedFrames: AVAudioFramePosition = 0
    @ObservationIgnored private var livePreviewSettledChunks: [String] = []

    private init(bridge: KeyboardBridge = .shared) {
        self.bridge = bridge
    }

    func startListening() {
        guard startToken == nil else { return }
        startToken = KeyboardDarwinNotification.observe(KeyboardDarwinNotification.startDictation) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.handleDarwinStart()
            }
        }
        stopToken = KeyboardDarwinNotification.observe(KeyboardDarwinNotification.stopDictation) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.finishDictation()
            }
        }
        cancelToken = KeyboardDarwinNotification.observe(KeyboardDarwinNotification.cancelDictation) { [weak self] in
            Task { @MainActor [weak self] in
                self?.cancelDictation()
            }
        }
    }

    func handleDictateDeepLink() {
        guard let id = prepareCapture(fromDeepLink: true) else { return }
        Task { @MainActor [weak self] in
            await self?.beginCapture(id: id, fromDeepLink: true)
        }
    }

    func activateWarmSession() async {
        do {
            if try startWarmSession() {
                await warmInstalledCohereIfAvailable()
            }
        } catch {
            phase = .error(error.localizedDescription)
        }
    }

    func deactivateWarmSession() {
        dictationID = nil
        stopWarmHeartbeatLoop()
        _ = stopAndDrainPcm()
        resetLiveFeedback()
        bridge.state = .idle
        phase = .idle
        isForegroundDictating = false
    }

    func finishDictation() async {
        guard isCapturing, let id = dictationID else { return }
        let settled = livePreviewSettledChunks.joined(separator: " ")
        let captured = stopAndDrainPcm()
        phase = .transcribing
        bridge.state = .transcribing
        statusSubtitle = "Transcribing on device…"
        KeyboardDarwinNotification.post(KeyboardDarwinNotification.resultUpdated)

        guard !captured.isEmpty, !settled.isEmpty || !VoiceCaptureRules.isSilent(pcm16Data: captured) else {
            reportDictationError("No speech", resumeWarm: true)
            return
        }

        do {
            let (rawText, modelUsed) = try await transcribePCM(captured, settled: settled, id: id)
            guard dictationID == id else { return }
            await deliverTranscript(rawText: rawText, modelUsed: modelUsed, id: id)
        } catch {
            guard dictationID == id else { return }
            reportDictationError(error.localizedDescription, resumeWarm: true)
        }
    }

    func cancelDictation() {
        guard dictationID != nil else {
            isForegroundDictating = false
            return
        }
        // Before a warm acknowledgement, the keyboard may already be falling back
        // to its own recorder. Don't start another audio graph in that case.
        let resumeWarm = (isForegroundDictating && isCapturing) || bridge.state == .recording
            || phase == .transcribing || phase == .translating
        dictationID = nil
        _ = stopAndDrainPcm()
        resetLiveFeedback()
        isForegroundDictating = false
        settleAfterDictation(resumeWarm: resumeWarm)
        KeyboardDarwinNotification.post(KeyboardDarwinNotification.resultUpdated)
    }

    private func handleDarwinStart() async {
        guard phase == .readyWarm, bridge.state == .warmReady,
              bridge.canStartWarmCapture(), warmSessionEnabled, isKeepaliveRunning,
              let id = prepareCapture(fromDeepLink: false) else { return }
        await beginCapture(id: id, fromDeepLink: false)
    }

    private func prepareCapture(fromDeepLink: Bool) -> UUID? {
        guard dictationID == nil else { return nil }
        let id = UUID()
        dictationID = id
        stopWarmHeartbeatLoop()
        bridge.state = .idle
        stopAudioEngine()
        resetLiveFeedback()
        phase = .idle
        isForegroundDictating = fromDeepLink
        statusSubtitle = "Starting microphone…"
        return id
    }

    private func beginCapture(id: UUID, fromDeepLink: Bool) async {
        guard dictationID == id else { return }
        let granted: Bool
        if AVAudioApplication.shared.recordPermission == .granted {
            granted = true
        } else if fromDeepLink {
            granted = await AVAudioApplication.requestRecordPermission()
        } else {
            granted = false
        }
        guard dictationID == id else { return }
        guard granted else {
            reportDictationError("Allow Microphone in Settings", resumeWarm: false)
            return
        }

        do {
            try configureBackgroundAudioSession()
            try startAudioCapture(id: id, fromDeepLink: fromDeepLink)
            phase = .listening
            statusSubtitle = fromDeepLink
                ? "Listening… tap Done, then switch back to paste."
                : "Listening hands-free in background…"
            if fromDeepLink {
                bridge.state = .recording
                KeyboardDarwinNotification.post(KeyboardDarwinNotification.resultUpdated)
            }
            Task { @MainActor [weak self] in
                guard let self, self.dictationID == id, self.isCapturing else { return }
                await self.warmInstalledCohereIfAvailable()
            }
        } catch {
            _ = stopAndDrainPcm()
            reportDictationError(error.localizedDescription, resumeWarm: false)
        }
    }

    private func configureBackgroundAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .spokenAudio,
            options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]
        )
        try session.setActive(true)
    }

    private func startAudioCapture(id: UUID, fromDeepLink: Bool) throws {
        pcm16Data.removeAll(keepingCapacity: true)
        let input = audioEngine.inputNode
        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw NSError(domain: "CodeGraffKeyboard", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Microphone input unavailable.",
            ])
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(VoiceCaptureRules.sampleRate),
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
            throw NSError(domain: "CodeGraffKeyboard", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Audio converter unavailable.",
            ])
        }

        input.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { [weak self] buffer, _ in
            let ratio = targetFormat.sampleRate / hwFormat.sampleRate
            let cap = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: cap) else { return }
            var err: NSError?
            var consumed = false
            converter.convert(to: outBuf, error: &err) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard err == nil, outBuf.frameLength > 0, let int16Ptr = outBuf.int16ChannelData?[0] else { return }
            let n = Int(outBuf.frameLength)
            let chunk = Data(bytes: int16Ptr, count: n * 2)
            var sum: Double = 0
            for i in 0..<n {
                let s = Double(int16Ptr[i]) / 32768.0
                sum += s * s
            }
            let rms = sqrt(sum / Double(max(1, n)))
            let level = max(0, min(1, (20 * log10(max(rms, 1e-6)) + 50) / 40))
            Task { @MainActor [weak self] in
                guard let self, self.dictationID == id, self.isCapturing else { return }
                let firstChunk = self.pcm16Data.isEmpty
                if self.pcm16Data.count < VoiceCaptureRules.maxAudioBytes {
                    self.pcm16Data.append(chunk)
                }
                self.liveLevel = level
                self.bridge.liveLevel = level
                if firstChunk, !fromDeepLink {
                    self.bridge.state = .recording
                    KeyboardDarwinNotification.post(KeyboardDarwinNotification.resultUpdated)
                }
                self.feedLivePreview(pcm16Data: chunk)
            }
        }
        hasInputTap = true
        try audioEngine.start()
        guard audioEngine.isRunning else {
            throw NSError(domain: "CodeGraffKeyboard", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Microphone input unavailable.",
            ])
        }
        isCapturing = true
        startLivePreviewIfInstalled(sampleRate: targetFormat.sampleRate, id: id)
    }

    private var isKeepaliveRunning: Bool {
        silentKeepaliveNode != nil && audioEngine.isRunning
    }

    private var warmSessionEnabled: Bool {
        let settings = bridge.settings
        return settings.keepWarmSession && settings.preferCohereWhenWarm
    }

    private func startSilentKeepaliveGraph() throws {
        let mainMixer = audioEngine.mainMixerNode
        let format = mainMixer.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "CodeGraffKeyboard", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Background audio output unavailable.",
            ])
        }
        let silent = AVAudioSourceNode(format: format) { _, _, _, audioBufferList in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for buffer in abl {
                guard let ptr = buffer.mData else { continue }
                memset(ptr, 0, Int(buffer.mDataByteSize))
            }
            return noErr
        }
        silentKeepaliveNode = silent
        audioEngine.attach(silent)
        audioEngine.connect(silent, to: mainMixer, format: format)
        mainMixer.outputVolume = 0
        try audioEngine.start()
        guard isKeepaliveRunning else {
            throw NSError(domain: "CodeGraffKeyboard", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Background audio did not start.",
            ])
        }
    }

    private func stopAudioEngine() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if hasInputTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasInputTap = false
        }
        if let silent = silentKeepaliveNode {
            audioEngine.detach(silent)
            silentKeepaliveNode = nil
        }
    }

    private func stopAndDrainPcm() -> Data {
        isCapturing = false
        stopLivePreview()
        stopAudioEngine()
        let out = pcm16Data
        pcm16Data.removeAll(keepingCapacity: false)
        return out
    }

    private func resetLiveFeedback() {
        liveLevel = 0
        bridge.liveLevel = 0
        bridge.clearLivePreviewText()
    }

    private func startLivePreviewIfInstalled(sampleRate: Double, id: UUID) {
        stopLivePreview()
        guard let inFmt = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ) else {
            return
        }
        livePreviewInputFormat = inFmt
        let (stream, cont) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(64))
        livePreviewContinuation = cont

        livePreviewTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let preferred = Locale.current
            var candidates: [Locale] = [preferred]
            for id in Locale.preferredLanguages.prefix(3) {
                candidates.append(Locale(identifier: id))
            }
            candidates.append(Locale(identifier: "en-US"))

            var chosenLocale: Locale?
            var useSpeech = true
            if SpeechTranscriber.isAvailable {
                let installed = await SpeechTranscriber.installedLocales
                for cand in candidates {
                    if let sup = await SpeechTranscriber.supportedLocale(equivalentTo: cand),
                       installed.contains(where: { $0.identifier(.bcp47) == sup.identifier(.bcp47) }) {
                        chosenLocale = sup
                        useSpeech = true
                        break
                    }
                }
            }
            if chosenLocale == nil {
                let installedDict = await DictationTranscriber.installedLocales
                for cand in candidates {
                    if let sup = await DictationTranscriber.supportedLocale(equivalentTo: cand),
                       installedDict.contains(where: { $0.identifier(.bcp47) == sup.identifier(.bcp47) }) {
                        chosenLocale = sup
                        useSpeech = false
                        break
                    }
                }
            }
            guard let locale = chosenLocale, !Task.isCancelled, self.dictationID == id, self.isCapturing else {
                cont.finish()
                return
            }

            let modules: [any SpeechModule]
            let speechMod: SpeechTranscriber?
            let dictMod: DictationTranscriber?
            if useSpeech {
                let m = SpeechTranscriber(
                    locale: locale,
                    transcriptionOptions: [],
                    reportingOptions: [.volatileResults, .fastResults],
                    attributeOptions: []
                )
                speechMod = m
                dictMod = nil
                modules = [m]
            } else {
                let m = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
                speechMod = nil
                dictMod = m
                modules = [m]
            }

            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules),
                  !Task.isCancelled, self.dictationID == id, self.isCapturing else {
                cont.finish()
                return
            }
            let analyzer = SpeechAnalyzer(
                modules: modules,
                options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
            )
            do {
                try await analyzer.prepareToAnalyze(in: format)
            } catch {
                cont.finish()
                return
            }
            guard !Task.isCancelled, self.dictationID == id, self.isCapturing else {
                await analyzer.cancelAndFinishNow()
                return
            }

            self.livePreviewAnalyzer = analyzer
            self.livePreviewFormat = format
            if format != inFmt {
                self.livePreviewConverter = AVAudioConverter(from: inFmt, to: format)
            }
            self.livePreviewReadTask = Task { @MainActor [weak self] in
                do {
                    if let speechMod {
                        for try await res in speechMod.results {
                            guard !Task.isCancelled, let self, self.dictationID == id else { return }
                            self.receiveLivePreview(String(res.text.characters), isFinal: res.isFinal)
                        }
                    } else if let dictMod {
                        for try await res in dictMod.results {
                            guard !Task.isCancelled, let self, self.dictationID == id else { return }
                            self.receiveLivePreview(String(res.text.characters), isFinal: res.isFinal)
                        }
                    }
                } catch {}
            }
            do {
                try await analyzer.start(inputSequence: stream)
            } catch {
                return
            }
            guard !Task.isCancelled, self.dictationID == id, self.isCapturing else { return }
            let backlog = self.livePreviewPending
            self.livePreviewPending.removeAll()
            for chunk in backlog {
                self.feedLivePreview(pcm16Data: chunk)
            }
        }
    }

    private func feedLivePreview(pcm16Data: Data) {
        guard isCapturing, !pcm16Data.isEmpty else { return }
        guard let format = livePreviewFormat,
              let inFmt = livePreviewInputFormat,
              let cont = livePreviewContinuation else {
            if livePreviewContinuation != nil && livePreviewPending.count < 24 {
                livePreviewPending.append(pcm16Data)
            }
            return
        }
        let frames = pcm16Data.count / 2
        guard frames > 0,
              let source = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(frames)) else {
            return
        }
        source.frameLength = AVAudioFrameCount(frames)
        pcm16Data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, let dst = source.int16ChannelData?[0] else { return }
            memcpy(dst, base, frames * 2)
        }
        let buffer: AVAudioPCMBuffer
        if let converter = livePreviewConverter {
            let ratio = format.sampleRate / inFmt.sampleRate
            let cap = AVAudioFrameCount((Double(frames) * ratio).rounded(.up) + 32)
            guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return }
            let box = CoordOneShotConverterInput(source)
            var err: NSError?
            converter.convert(to: converted, error: &err) { _, status in box.next(status) }
            guard err == nil, converted.frameLength > 0 else { return }
            buffer = converted
        } else {
            buffer = source
        }
        let ts = CMTime(value: livePreviewFedFrames, timescale: CMTimeScale(format.sampleRate))
        livePreviewFedFrames += AVAudioFramePosition(buffer.frameLength)
        cont.yield(AnalyzerInput(buffer: buffer, bufferStartTime: ts))
    }

    private func receiveLivePreview(_ rawText: String, isFinal: Bool) {
        guard isCapturing else { return }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            if !trimmed.isEmpty {
                livePreviewSettledChunks.append(trimmed)
            }
            bridge.liveSettledText = livePreviewSettledChunks.joined(separator: " ")
            bridge.liveVolatileText = ""
        } else {
            bridge.liveSettledText = livePreviewSettledChunks.joined(separator: " ")
            bridge.liveVolatileText = trimmed
        }
    }

    private func stopLivePreview() {
        livePreviewContinuation?.finish()
        livePreviewContinuation = nil
        livePreviewTask?.cancel()
        livePreviewTask = nil
        livePreviewReadTask?.cancel()
        livePreviewReadTask = nil
        if let analyzer = livePreviewAnalyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        livePreviewAnalyzer = nil
        livePreviewFormat = nil
        livePreviewInputFormat = nil
        livePreviewConverter = nil
        livePreviewPending.removeAll()
        livePreviewFedFrames = 0
        livePreviewSettledChunks.removeAll()
    }

    private func preferredLocalCohereModelId() -> String? {
        let stored = VoiceTranscriptionRules.resolveProvider(
            storedRaw: UserDefaults.standard.string(forKey: TranscriptionProvider.storageKey)
        )
        if stored.isOnDeviceLocal, let id = stored.modelId,
           OnDeviceCohereManager.shared.dictationStatus(modelId: id).installed {
            return id
        }
        for id in [VoiceTranscriptionRules.cohere2BModelId, VoiceTranscriptionRules.cohereModelId] {
            if OnDeviceCohereManager.shared.dictationStatus(modelId: id).installed {
                return id
            }
        }
        return nil
    }

    private func warmInstalledCohereIfAvailable() async {
        guard let id = preferredLocalCohereModelId() else { return }
        await OnDeviceCohereManager.shared.warmUp(modelId: id)
    }

    private func transcribePCM(_ pcm16Data: Data, settled: String, id: UUID) async throws -> (String, String) {
        let cohereModel = preferredLocalCohereModelId()
        let text = try await KeyboardCapturePhase.recognize(settled: settled, primary: {
            guard let cohereModel else { return "" }
            self.activeModelLabel = cohereModel == VoiceTranscriptionRules.cohere2BModelId ? "Cohere 2B" : "Cohere Nano"
            return try await OnDeviceCohereManager.shared.transcribeAudio(pcm16Data: pcm16Data, modelId: cohereModel).text
        }, retry: {
            guard self.dictationID == id else { throw CancellationError() }
            self.activeModelLabel = "Apple Speech"
            let wavURL = self.writeWavFile(pcm16Data: pcm16Data)
            defer { try? FileManager.default.removeItem(at: wavURL) }
            return try await self.transcribeWavWithAppleSpeech(wavURL, onDeviceOnly: cohereModel != nil)
        })
        return (text, activeModelLabel)
    }

    private func transcribeWavWithAppleSpeech(_ url: URL, onDeviceOnly: Bool) async throws -> String {
        let preferred = Locale.current
        if let resolved = await resolveSpeechLocale(preferred: preferred) {
            let file = try AVAudioFile(forReading: url)
            if resolved.isSpeechModule {
                let transcriber = SpeechTranscriber(locale: resolved.locale, preset: .transcription)
                let analyzer = SpeechAnalyzer(
                    modules: [transcriber],
                    options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
                )
                async let text: String = {
                    var parts: [String] = []
                    for try await result in transcriber.results where result.isFinal {
                        let s = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty { parts.append(s) }
                    }
                    return parts.joined(separator: " ")
                }()
                try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
                let joined = try await text
                if !joined.isEmpty { return joined }
            } else {
                let transcriber = DictationTranscriber(locale: resolved.locale, preset: .longDictation)
                let analyzer = SpeechAnalyzer(
                    modules: [transcriber],
                    options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
                )
                async let text: String = {
                    var parts: [String] = []
                    for try await result in transcriber.results where result.isFinal {
                        let s = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty { parts.append(s) }
                    }
                    return parts.joined(separator: " ")
                }()
                try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
                let joined = try await text
                if !joined.isEmpty { return joined }
            }
        }
        // Recovering a local model failure must never introduce a network request.
        if onDeviceOnly { return "" }
        return try await transcribeWavWithSFSpeechFallback(url, locale: preferred)
    }

    private func resolveSpeechLocale(preferred: Locale) async -> (locale: Locale, isSpeechModule: Bool)? {
        let candidates = [preferred, Locale(identifier: "en-US")]
        if SpeechTranscriber.isAvailable {
            for candidate in candidates {
                if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: candidate) {
                    return (supported, true)
                }
            }
        }
        for candidate in candidates {
            if let supported = await DictationTranscriber.supportedLocale(equivalentTo: candidate) {
                return (supported, false)
            }
        }
        return nil
    }

    private func transcribeWavWithSFSpeechFallback(_ url: URL, locale: Locale) async throws -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            return ""
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        return try await withCheckedThrowingContinuation { cont in
            var done = false
            let lock = NSLock()
            recognizer.recognitionTask(with: request) { result, error in
                lock.lock()
                defer { lock.unlock() }
                guard !done else { return }
                if let error {
                    done = true
                    cont.resume(throwing: error)
                    return
                }
                guard let result, result.isFinal else { return }
                done = true
                cont.resume(returning: result.bestTranscription.formattedString)
            }
        }
    }

    private func deliverTranscript(rawText: String, modelUsed: String, id: UUID) async {
        guard dictationID == id else { return }
        let settings = bridge.settings
        let tidied = DictationTextFormatter.tidy(rawText)
        resetLiveFeedback()
        guard !tidied.isEmpty else {
            reportDictationError("No speech", resumeWarm: true)
            return
        }

        let rules = DictationTextFormatter.parseReplacements(settings.replacements)
        var working = DictationTextFormatter.applyReplacements(tidied, rules: rules)
        var translatedTarget: String?

        if settings.translateEnabled {
            phase = .translating
            statusSubtitle = "Translating on device…"
            switch await DictationTranslation.translateIfInstalled(working, targetCode: settings.translateTargetCode) {
            case .translated(let translated):
                working = translated
                translatedTarget = settings.translateTargetCode
            case .unchanged(let same):
                working = same
            case .packNotInstalled, .failed:
                break
            }
        }

        guard dictationID == id else { return }
        let clean = DictationTextFormatter.formatForInsertion(
            raw: working,
            settings: settings,
            beforeCursor: nil,
            appendSmartLeadingSpace: false
        )

        let transcriptID = UUID().uuidString.lowercased()
        let now = Date().timeIntervalSince1970
        bridge.publishPendingTranscript(KeyboardPendingTranscript(
            id: transcriptID,
            text: clean,
            rawText: tidied,
            createdAt: now,
            translatedTarget: translatedTarget
        ))
        bridge.appendHistory(KeyboardDictationHistoryItem(
            id: transcriptID,
            text: clean,
            rawText: tidied,
            createdAt: now,
            model: modelUsed,
            translatedTarget: translatedTarget
        ))
        dictationID = nil
        isForegroundDictating = false
        settleAfterDictation(resumeWarm: true)
        statusSubtitle = "Ready — switch back to your app to insert text."
        KeyboardDarwinNotification.post(KeyboardDarwinNotification.resultUpdated)
    }

    private func reportDictationError(_ message: String, resumeWarm: Bool) {
        dictationID = nil
        resetLiveFeedback()
        phase = .error(message)
        bridge.state = .error(message)
        statusSubtitle = message
        if resumeWarm { isForegroundDictating = false }
        KeyboardDarwinNotification.post(KeyboardDarwinNotification.resultUpdated)

        guard resumeWarm, warmSessionEnabled else { return }
        // The bridge has a single state slot. Let the keyboard observe the error
        // before replacing it with readiness for the next tap.
        heartbeatTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.heartbeatTask = nil
            guard self.dictationID == nil, self.bridge.state == .error(message), self.warmSessionEnabled else { return }
            self.settleAfterDictation(resumeWarm: true)
        }
    }

    private func settleAfterDictation(resumeWarm: Bool) {
        if resumeWarm, (try? startWarmSession()) == true {
            return
        }
        bridge.state = .idle
        phase = .idle
    }

    private func startWarmSession() throws -> Bool {
        guard dictationID == nil, warmSessionEnabled else { return false }
        stopWarmHeartbeatLoop()
        if bridge.state == .warmReady { bridge.state = .idle }
        if phase == .readyWarm { phase = .idle }
        stopAudioEngine()
        do {
            try configureBackgroundAudioSession()
            try startSilentKeepaliveGraph()
        } catch {
            stopAudioEngine()
            throw error
        }
        guard warmSessionEnabled else {
            stopAudioEngine()
            return false
        }
        phase = .readyWarm
        bridge.state = .warmReady
        bridge.warmHeartbeat = Date().timeIntervalSince1970
        startWarmHeartbeatLoop()
        return true
    }

    private func stopWarmHeartbeatLoop() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        bridge.warmHeartbeat = 0
    }

    private func startWarmHeartbeatLoop() {
        heartbeatTask = Task { @MainActor [weak self] in
            let start = Date()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard !Task.isCancelled, let self else { return }
                guard Date().timeIntervalSince(start) < KeyboardBridge.warmLifetimeSeconds,
                      self.warmSessionEnabled, self.isKeepaliveRunning,
                      self.phase == .readyWarm, self.bridge.state == .warmReady else { break }
                self.bridge.warmHeartbeat = Date().timeIntervalSince1970
            }
            // A cancelled loop no longer owns the shared state or audio engine.
            guard !Task.isCancelled, let self else { return }
            self.stopWarmHeartbeatLoop()
            if self.bridge.state == .warmReady { self.bridge.state = .idle }
            if self.phase == .readyWarm { self.phase = .idle }
            self.stopAudioEngine()
        }
    }

    private func writeWavFile(pcm16Data: Data) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cg-coord-\(UUID().uuidString.lowercased()).wav")
        var wav = Data()
        let byteRate = UInt32(VoiceCaptureRules.sampleRate * 2)
        let dataSize = UInt32(pcm16Data.count)
        let riffSize = UInt32(36 + pcm16Data.count)
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            wav.append(Data(bytes: &le, count: MemoryLayout<T>.size))
        }
        wav.append(contentsOf: "RIFF".utf8)
        appendLE(riffSize)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(UInt32(VoiceCaptureRules.sampleRate))
        appendLE(byteRate)
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        wav.append(pcm16Data)
        try? wav.write(to: url, options: .atomic)
        return url
    }
}

private final class CoordOneShotConverterInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else {
            status.pointee = .noDataNow
            return nil
        }
        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}
