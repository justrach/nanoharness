// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import AVFoundation
import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class KeyboardLocalDictation {
    enum Phase: Equatable {
        case idle
        case starting
        case recording(viaWarmHost: Bool)
        case transcribing
        case translating

        var isActive: Bool {
            self != .idle
        }
    }

    enum BannerAction: Equatable {
        case dismiss
        case openKeyboardSetup
        case openDictateInApp
    }

    private(set) var phase: Phase = .idle
    private(set) var settings: KeyboardDictationSettings
    private(set) var liveLevel: Double = 0
    private(set) var liveSettledText: String = ""
    private(set) var liveVolatileText: String = ""
    private(set) var bannerMessage: String?
    private(set) var bannerAction: BannerAction = .dismiss
    private(set) var isWarmHostReady = false
    private(set) var lastUndo: DictationUndo?

    var showOpenSettingsAction: Bool {
        bannerAction == .openKeyboardSetup || bannerAction == .openDictateInApp
    }

    @ObservationIgnored var onInsertText: ((String) -> Void)?
    @ObservationIgnored var beforeCursorProvider: (() -> String?)?
    @ObservationIgnored var afterCursorProvider: (() -> String?)?
    @ObservationIgnored var responderProvider: (() -> UIResponder?)?
    @ObservationIgnored var hostViewProvider: (() -> UIView?)?
    @ObservationIgnored var onStateChanged: (() -> Void)?

    @ObservationIgnored private static var sharedCapture: KeyboardWebCapture?
    @ObservationIgnored private static let audioSessionQueue = DispatchQueue(label: "com.codegraff.keyboard.audiosession")
    @ObservationIgnored private static let warmAckTimeout: Duration = .milliseconds(800)

    @ObservationIgnored private let bridge: KeyboardBridge
    @ObservationIgnored private weak var hostView: UIView?
    @ObservationIgnored private var wavWriter: StreamingWavFileWriter?
    @available(iOS 26.0, *)
    @ObservationIgnored private var liveTranscriber: AppleLiveTranscriber?
    @ObservationIgnored private var darwinToken: UUID?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var warmWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var startWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    @ObservationIgnored private var stopContinuation: CheckedContinuation<URL, Error>?
    @ObservationIgnored private var awaitingWarmAck = false
    @ObservationIgnored private var hasFullAccessCache = false

    init(bridge: KeyboardBridge = .shared) {
        self.bridge = bridge
        self.settings = bridge.settings
        self.isWarmHostReady = bridge.isWarmActive()
        startObservingBridge()
    }

    static func allowHapticsWhileRecording() {
        audioSessionQueue.async {
            try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        }
    }

    func prepareCapture(in host: UIView) {
        self.hostView = host
        if let existing = Self.sharedCapture, existing.isTornDown {
            Self.sharedCapture = nil
        }
        if let shared = Self.sharedCapture {
            shared.attach(to: host)
            if phase == .idle {
                wireCaptureEvents(shared)
            }
            return
        }
        let capture = KeyboardWebCapture(host: host)
        Self.sharedCapture = capture
        wireCaptureEvents(capture)
    }

    func detachCapture() {
        guard case .idle = phase else { return }
        Self.sharedCapture?.detach()
    }

    func evictCaptureOnMemoryWarning() {
        guard case .idle = phase else { return }
        Self.sharedCapture?.tearDown()
        Self.sharedCapture = nil
    }

    func refreshFromBridge(hasFullAccess: Bool) {
        hasFullAccessCache = hasFullAccess
        bridge.lastObservedFullAccess = hasFullAccess
        bridge.lastKeyboardSeenAt = Date().timeIntervalSince1970
        settings = bridge.settings
        isWarmHostReady = bridge.isWarmActive()
        consumePendingTranscriptIfAny()
        onStateChanged?()
    }

    func toggleTranslate() {
        bridge.updateSettings { $0.translateEnabled.toggle() }
        settings = bridge.settings
        onStateChanged?()
    }

    func setTranslateTarget(code: String) {
        bridge.updateSettings {
            $0.translateEnabled = true
            $0.translateTargetCode = code
        }
        settings = bridge.settings
        onStateChanged?()
    }

    func cycleTranslateTarget() {
        let targets = TranslationTarget.all
        let currentCode = settings.translateTargetCode
        let nextIndex = ((targets.firstIndex { $0.code.caseInsensitiveCompare(currentCode) == .orderedSame } ?? 1) + 1) % targets.count
        let next = targets[nextIndex]
        setTranslateTarget(code: next.code)
    }

    func dismissBanner() {
        bannerMessage = nil
        bannerAction = .dismiss
        onStateChanged?()
    }

    func clearUndo() {
        guard lastUndo != nil else { return }
        lastUndo = nil
        onStateChanged?()
    }

    func performBannerAction() {
        switch bannerAction {
        case .dismiss:
            dismissBanner()
        case .openKeyboardSetup:
            openKeyboardSetupInHostApp()
        case .openDictateInApp:
            openDictateInHostApp()
        }
    }

    func handleMicTap(hasFullAccess: Bool) {
        hasFullAccessCache = hasFullAccess
        switch phase {
        case .starting:
            cancel()
        case .recording:
            finishDictation()
        case .transcribing, .translating:
            return
        case .idle:
            startDictation(hasFullAccess: hasFullAccess)
        }
    }

    func beginHoldToTalk(hasFullAccess: Bool) {
        hasFullAccessCache = hasFullAccess
        guard phase == .idle else { return }
        startDictation(hasFullAccess: hasFullAccess)
    }

    func finishDictation() {
        switch phase {
        case .recording(let viaWarmHost):
            if viaWarmHost {
                setPhase(.transcribing)
                KeyboardDarwinNotification.post(KeyboardDarwinNotification.stopDictation)
            } else {
                stopLocalCaptureAndTranscribe()
            }
        case .starting:
            cancel()
        case .idle, .transcribing, .translating:
            break
        }
    }

    func cancel() {
        warmWatchdogTask?.cancel()
        warmWatchdogTask = nil
        startWatchdogTask?.cancel()
        startWatchdogTask = nil
        stopTask?.cancel()
        stopTask = nil
        awaitingWarmAck = false

        if case .recording(let viaWarmHost) = phase, viaWarmHost {
            KeyboardDarwinNotification.post(KeyboardDarwinNotification.cancelDictation)
        }
        Self.sharedCapture?.stop(discardPendingBuffer: true)
        stopLiveTranscriber()
        wavWriter?.abortAndDelete()
        wavWriter = nil
        if let cont = stopContinuation {
            stopContinuation = nil
            cont.resume(throwing: CancellationError())
        }
        pollTask?.cancel()
        pollTask = nil
        liveLevel = 0
        liveSettledText = ""
        liveVolatileText = ""
        setPhase(.idle)
    }

    func openKeyboardSetupInHostApp() {
        guard let url = URL(string: "harness://keyboard") else { return }
        _ = ContainingAppOpener.openURL(url, from: responderProvider?())
    }

    func openDictateInHostApp() {
        guard let url = URL(string: "harness://dictate") else { return }
        if !ContainingAppOpener.openURL(url, from: responderProvider?()) {
            bannerMessage = "Open CodeGraff app to dictate"
            bannerAction = .dismiss
            onStateChanged?()
        }
    }

    private func startDictation(hasFullAccess: Bool) {
        dismissBanner()
        clearUndo()
        liveSettledText = ""
        liveVolatileText = ""
        Self.allowHapticsWhileRecording()

        guard hasFullAccess else {
            bannerMessage = "Enable Allow Full Access in Settings"
            bannerAction = .openKeyboardSetup
            onStateChanged?()
            return
        }

        // Path A: Try warm Cohere host session with an 800 ms acknowledgement watchdog so we
        // never hang if iOS suspended the containing app in the background.
        if settings.preferCohereWhenWarm && bridge.isWarmActive() {
            isWarmHostReady = true
            awaitingWarmAck = true
            if case .error = bridge.state {
                bridge.state = .warmReady
            }
            setPhase(.starting)
            KeyboardDarwinNotification.post(KeyboardDarwinNotification.startDictation)
            startWarmPolling()
            armWarmAckWatchdog()
            return
        }

        startInKeyboardCapture()
    }

    private func armWarmAckWatchdog() {
        warmWatchdogTask?.cancel()
        warmWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.warmAckTimeout)
            guard let self, self.awaitingWarmAck, self.phase == .starting else { return }
            self.awaitingWarmAck = false
            self.pollTask?.cancel()
            self.pollTask = nil
            self.bridge.warmHeartbeat = 0
            self.bridge.state = .idle
            self.isWarmHostReady = false
            KeyboardDarwinNotification.post(KeyboardDarwinNotification.cancelDictation)
            self.startInKeyboardCapture()
        }
    }

    private func startInKeyboardCapture() {
        guard let host = hostView ?? hostViewProvider?() else {
            openDictateInHostApp()
            return
        }
        prepareCapture(in: host)
        guard let capture = Self.sharedCapture else {
            openDictateInHostApp()
            return
        }

        if let cap = capture.capability, (!cap.hasGetUserMedia || !cap.hasAudioContext) {
            bannerMessage = "Lockdown Mode blocks mic — tap to use CodeGraff"
            bannerAction = .openDictateInApp
            setPhase(.idle)
            return
        }

        wavWriter?.abortAndDelete()
        wavWriter = nil
        stopLiveTranscriber()
        setPhase(.starting)
        wireCaptureEvents(capture)
        capture.start(voiceIsolation: true)

        startWatchdogTask?.cancel()
        startWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4.5))
            guard let self, self.phase == .starting, !self.awaitingWarmAck else { return }
            self.cancel()
            self.openDictateInHostApp()
        }
    }

    private func wireCaptureEvents(_ capture: KeyboardWebCapture) {
        capture.onEvent = { [weak self] event in
            self?.handleCaptureEvent(event)
        }
    }

    private func handleCaptureEvent(_ event: KeyboardWebCapture.Event) {
        switch event {
        case .loaded:
            break
        case .capability(let cap):
            if !cap.hasGetUserMedia || !cap.hasAudioContext, phase == .starting {
                startWatchdogTask?.cancel()
                bannerMessage = "Mic blocked here — tap to open CodeGraff"
                bannerAction = .openDictateInApp
                setPhase(.idle)
            }
        case .started(let sampleRate, _, _):
            startWatchdogTask?.cancel()
            startWatchdogTask = nil
            Self.allowHapticsWhileRecording()
            let wavURL = KeyboardAppGroup.tempAudioDirectory
                .appendingPathComponent("take-\(UUID().uuidString.lowercased()).wav")
            do {
                wavWriter = try StreamingWavFileWriter(url: wavURL, sampleRate: Int(sampleRate.rounded()))
            } catch {
                wavWriter = nil
                Self.sharedCapture?.stop(discardPendingBuffer: true)
                bannerMessage = error.localizedDescription
                bannerAction = .dismiss
                setPhase(.idle)
                return
            }
            startLiveTranscriberIfInstalled(sampleRate: sampleRate)
            setPhase(.recording(viaWarmHost: false))

        case .samples(let pcm, let peak):
            guard case .recording(viaWarmHost: false) = phase else { return }
            try? wavWriter?.append(pcm16Data: pcm, peak: peak)
            if #available(iOS 26.0, *) {
                liveTranscriber?.append(pcm)
            }
            let dbLevel = max(0, min(1, (20 * log10(max(Double(peak), 1e-5)) + 50) / 40))
            liveLevel = liveLevel * 0.45 + dbLevel * 0.55
            onStateChanged?()

        case .stopped:
            guard let cont = stopContinuation else { return }
            stopContinuation = nil
            finishFinalizingWav(into: cont)

        case .failed(let message):
            startWatchdogTask?.cancel()
            startWatchdogTask = nil
            let wasStarting = phase == .starting
            stopLiveTranscriber()
            wavWriter?.abortAndDelete()
            wavWriter = nil
            liveLevel = 0
            if let cont = stopContinuation {
                stopContinuation = nil
                cont.resume(throwing: KeyboardWebCapture.CaptureErrorMessage(message))
            } else {
                setPhase(.idle)
                if message.localizedCaseInsensitiveContains("NotAllowedError")
                    || message.localizedCaseInsensitiveContains("Permission")
                    || message.localizedCaseInsensitiveContains("denied") {
                    bannerMessage = "Allow Microphone in CodeGraff"
                    bannerAction = .openDictateInApp
                    onStateChanged?()
                } else if wasStarting {
                    openDictateInHostApp()
                } else {
                    bannerMessage = message
                    bannerAction = .openDictateInApp
                    onStateChanged?()
                }
            }

        case .processTerminated:
            Self.sharedCapture = nil
            if let cont = stopContinuation {
                stopContinuation = nil
                finishFinalizingWav(into: cont)
            } else if phase.isActive {
                stopLiveTranscriber()
                wavWriter?.abortAndDelete()
                wavWriter = nil
                setPhase(.idle)
                bannerMessage = "Microphone restarted — tap to dictate"
                bannerAction = .dismiss
                onStateChanged?()
            }
        }
    }

    private func startLiveTranscriberIfInstalled(sampleRate: Double) {
        guard #available(iOS 26.0, *) else { return }
        Task { @MainActor [weak self] in
            guard let self,
                  let resolved = await KeyboardSpeech.resolveLocale(),
                  resolved.isInstalled,
                  case .recording(viaWarmHost: false) = self.phase else {
                return
            }
            let live = AppleLiveTranscriber(
                locale: resolved.locale,
                moduleKind: resolved.moduleKind,
                sampleRate: sampleRate
            )
            live?.onUpdate = { [weak self] update in
                guard let self else { return }
                self.liveSettledText = update.settled
                self.liveVolatileText = update.volatile
                self.onStateChanged?()
            }
            self.liveTranscriber = live
        }
    }

    private func stopLiveTranscriber() {
        if #available(iOS 26.0, *) {
            liveTranscriber?.stop()
            liveTranscriber = nil
        }
    }

    private func finishFinalizingWav(into continuation: CheckedContinuation<URL, Error>) {
        guard let writer = wavWriter else {
            continuation.resume(throwing: KeyboardSpeech.SpeechError.empty)
            return
        }
        wavWriter = nil
        do {
            let bytes = try writer.finalize()
            guard bytes > 0, writer.maxPeak > 0.002 else {
                writer.abortAndDelete()
                continuation.resume(throwing: KeyboardSpeech.SpeechError.empty)
                return
            }
            continuation.resume(returning: writer.url)
        } catch {
            writer.abortAndDelete()
            continuation.resume(throwing: error)
        }
    }

    private func stopLocalCaptureAndTranscribe() {
        setPhase(.transcribing)
        let capturedLiveFallback: String = {
            if #available(iOS 26.0, *), let live = liveTranscriber?.latestText.combined {
                return live
            }
            return [liveSettledText, liveVolatileText]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }()
        stopLiveTranscriber()

        stopTask?.cancel()
        stopTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let wavURL = try await self.stopWebCaptureAndFinalizeWav()
                defer { try? FileManager.default.removeItem(at: wavURL) }
                let hints = DictationTextFormatter.parseReplacements(self.settings.replacements)
                    .map(\.to)
                    .filter { !$0.isEmpty }
                let raw: String
                do {
                    raw = try await KeyboardSpeech.transcribeFile(at: wavURL, hints: hints)
                } catch KeyboardSpeech.SpeechError.empty where !capturedLiveFallback.isEmpty {
                    raw = capturedLiveFallback
                } catch {
                    if !capturedLiveFallback.isEmpty {
                        raw = capturedLiveFallback
                    } else {
                        throw error
                    }
                }
                await self.deliverRawText(raw, modelLabel: "Apple Speech", alreadyTranslated: false)
            } catch is CancellationError {
                self.setPhase(.idle)
            } catch let speechError as KeyboardSpeech.SpeechError {
                self.liveLevel = 0
                self.setPhase(.idle)
                switch speechError {
                case .modelNotInstalled, .noLocale:
                    self.bannerMessage = speechError.localizedDescription
                    self.bannerAction = .openDictateInApp
                case .empty, .failed:
                    self.bannerMessage = speechError.localizedDescription
                    self.bannerAction = .dismiss
                }
                self.onStateChanged?()
            } catch {
                self.liveLevel = 0
                self.setPhase(.idle)
                self.bannerMessage = error.localizedDescription
                self.bannerAction = .openDictateInApp
                self.onStateChanged?()
            }
        }
    }

    private func stopWebCaptureAndFinalizeWav() async throws -> URL {
        guard let capture = Self.sharedCapture else {
            throw KeyboardSpeech.SpeechError.empty
        }
        return try await withCheckedThrowingContinuation { cont in
            self.stopContinuation = cont
            capture.stop(discardPendingBuffer: false)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                if let pending = self?.stopContinuation {
                    self?.stopContinuation = nil
                    self?.finishFinalizingWav(into: pending)
                }
            }
        }
    }

    private func startObservingBridge() {
        darwinToken = KeyboardDarwinNotification.observe(KeyboardDarwinNotification.resultUpdated) {
            Task { @MainActor [weak self] in
                self?.consumePendingTranscriptIfAny()
                self?.syncStateFromWarmHost()
            }
        }
    }

    private func startWarmPolling() {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.liveLevel = self.bridge.liveLevel
                self.consumePendingTranscriptIfAny()
                self.syncStateFromWarmHost()
                if case .idle = self.phase {
                    return
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func syncStateFromWarmHost() {
        isWarmHostReady = bridge.isWarmActive()
        switch bridge.state {
        case .recording:
            awaitingWarmAck = false
            warmWatchdogTask?.cancel()
            warmWatchdogTask = nil
            if phase == .starting || phase == .recording(viaWarmHost: true) {
                setPhase(.recording(viaWarmHost: true))
            }
        case .transcribing:
            awaitingWarmAck = false
            warmWatchdogTask?.cancel()
            if phase.isActive {
                setPhase(.transcribing)
            }
        case .error(let msg):
            awaitingWarmAck = false
            warmWatchdogTask?.cancel()
            if phase.isActive {
                liveLevel = 0
                setPhase(.idle)
                bannerMessage = msg
                bannerAction = msg.localizedCaseInsensitiveContains("Microphone") ? .openDictateInApp : .dismiss
                onStateChanged?()
            }
        case .idle, .warmReady:
            break
        }
    }

    func consumePendingTranscriptIfAny() {
        guard let item = bridge.consumePendingTranscript() else { return }
        awaitingWarmAck = false
        warmWatchdogTask?.cancel()
        pollTask?.cancel()
        pollTask = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            let alreadyTranslated = item.translatedTarget != nil
            await self.deliverRawText(
                item.text,
                modelLabel: "Cohere",
                alreadyTranslated: alreadyTranslated,
                originalRaw: item.rawText
            )
        }
    }

    private func deliverRawText(
        _ raw: String,
        modelLabel: String,
        alreadyTranslated: Bool,
        originalRaw: String? = nil
    ) async {
        settings = bridge.settings
        let tidied = DictationTextFormatter.tidy(raw)
        guard !tidied.isEmpty else {
            liveLevel = 0
            liveSettledText = ""
            liveVolatileText = ""
            setPhase(.idle)
            bannerMessage = "Didn't catch anything."
            bannerAction = .dismiss
            onStateChanged?()
            return
        }

        let rules = DictationTextFormatter.parseReplacements(settings.replacements)
        var working = DictationTextFormatter.applyReplacements(tidied, rules: rules)
        var targetBadge: String?

        if settings.translateEnabled && !alreadyTranslated {
            setPhase(.translating)
            switch await DictationTranslation.translateIfInstalled(working, targetCode: settings.translateTargetCode) {
            case .translated(let out):
                working = out
                targetBadge = settings.translateTargetCode
            case .unchanged(let same):
                working = same
            case .packNotInstalled(_, let tgt):
                let targetName = TranslationTarget.find(code: tgt).shortCode
                bannerMessage = "Download \(targetName) pack in CodeGraff"
                bannerAction = .openKeyboardSetup
            case .failed:
                bannerMessage = "Translation unavailable"
                bannerAction = .dismiss
            }
        } else if let rawPrev = originalRaw, !rawPrev.isEmpty, settings.translateEnabled {
            targetBadge = settings.translateTargetCode
        }

        let before = beforeCursorProvider?() ?? ""
        let after = afterCursorProvider?() ?? ""
        let formatted = DictationTextFormatter.formatForInsertion(
            raw: working,
            settings: settings,
            beforeCursor: before
        )

        liveLevel = 0
        liveSettledText = ""
        liveVolatileText = ""
        guard !formatted.isEmpty else {
            setPhase(.idle)
            return
        }

        lastUndo = DictationUndo(text: formatted, before: before, after: after)
        onInsertText?(formatted)
        setPhase(.idle)

        if originalRaw == nil {
            bridge.appendHistory(KeyboardDictationHistoryItem(
                id: UUID().uuidString.lowercased(),
                text: formatted.trimmingCharacters(in: .whitespaces),
                rawText: tidied,
                createdAt: Date().timeIntervalSince1970,
                model: modelLabel,
                translatedTarget: targetBadge
            ))
        }
    }

    private func setPhase(_ next: Phase) {
        if phase != next {
            phase = next
        }
        onStateChanged?()
    }

    deinit {
        if let darwinToken {
            KeyboardDarwinNotification.removeObserver(name: KeyboardDarwinNotification.resultUpdated, token: darwinToken)
        }
        pollTask?.cancel()
        warmWatchdogTask?.cancel()
        startWatchdogTask?.cancel()
        stopTask?.cancel()
    }
}

private extension KeyboardWebCapture {
    struct CaptureErrorMessage: Error, LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
