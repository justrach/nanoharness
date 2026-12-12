// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import AVFoundation
import Darwin
import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class KeyboardLocalDictation {
    typealias Phase = KeyboardCapturePhase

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

    static var isMicrophoneAllowed: Bool {
        AVAudioApplication.shared.recordPermission == .granted || KeyboardBridge.shared.appMicrophoneAllowed
    }

    /// Headroom thresholds in bytes before spawning/using in-extension WebKit capture so the
    /// keyboard stays well below iOS's extension jetsam ceiling.
    private static let startHeadroomNeeded: UInt64 = 32 * 1_048_576
    private static let restartHeadroomNeeded: UInt64 = 24 * 1_048_576

    var hasMemoryToStart: Bool {
        let headroom = UInt64(os_proc_available_memory())
        let warm = Self.sharedCapture != nil && Self.sharedCapture?.isTornDown == false
        return headroom == 0 || headroom >= (warm ? Self.restartHeadroomNeeded : Self.startHeadroomNeeded)
    }

    @ObservationIgnored var onInsertText: ((String) -> Void)?
    @ObservationIgnored var keyboardVisible = false
    @ObservationIgnored private var deliveringPendingID: String?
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
    @ObservationIgnored private var pendingPreview = Data()
    @ObservationIgnored private var stopTimeout: Task<Void, Never>?
    @ObservationIgnored private var flushedBytes = 0
    @ObservationIgnored private var darwinToken: UUID?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var warmWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var startWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var bannerTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    @ObservationIgnored private var stopContinuation: CheckedContinuation<URL, Error>?
    @ObservationIgnored private var awaitingWarmAck = false
    @ObservationIgnored private var armedCaptureStarted = false
    @ObservationIgnored private var recordingStartedAt: TimeInterval?

    init(bridge: KeyboardBridge = .shared) {
        self.bridge = bridge
        self.settings = bridge.settings
        self.isWarmHostReady = bridge.canStartWarmCapture()
        startObservingBridge()
    }

    static func allowHapticsWhileRecording() {
        audioSessionQueue.async {
            try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        }
    }

    func prepareCapture(in host: UIView, hasFullAccess: Bool = true) {
        self.hostView = host
        guard hasFullAccess, Self.isMicrophoneAllowed, hasMemoryToStart else { return }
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
        guard phase == .idle else { return }
        Self.sharedCapture?.detach()
    }

    func evictCaptureOnMemoryWarning() {
        guard phase == .idle else { return }
        Self.sharedCapture?.tearDown()
        Self.sharedCapture = nil
    }

    func refreshFromBridge(hasFullAccess: Bool) {
        settings = bridge.settings
        isWarmHostReady = bridge.canStartWarmCapture()
        consumePendingTranscriptIfAny()
        if let host = hostView {
            prepareCapture(in: host, hasFullAccess: hasFullAccess)
        }
        onStateChanged?()
    }

    func setStyle(_ choice: DictationStyleChoice) {
        bridge.updateSettings { choice.apply(to: &$0) }
        settings = bridge.settings
        onStateChanged?()
    }

    func setTranslateEnabled(_ enabled: Bool) {
        bridge.updateSettings { $0.translateEnabled = enabled }
        settings = bridge.settings
        onStateChanged?()
    }

    func toggleTranslate() {
        setTranslateEnabled(!settings.translateEnabled)
    }

    func setTranslateTarget(code: String) {
        bridge.updateSettings {
            $0.translateEnabled = true
            $0.translateTargetCode = code
        }
        settings = bridge.settings
        onStateChanged?()
    }

    func dismissBanner() {
        bannerTimeoutTask?.cancel()
        bannerTimeoutTask = nil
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

    // MARK: - Touch-Down Arming & Lifecycle

    /// Pre-arms WebKit microphone capture on voice key touch-down so audio starts opening while
    /// the finger presses; abandoned silently if the user slides into the style menu.
    func armCaptureOnPress(hasFullAccess: Bool) {
        guard phase == .idle,
              hasFullAccess,
              Self.isMicrophoneAllowed,
              hasMemoryToStart,
              !bridge.canStartWarmCapture(),
              let host = hostView ?? hostViewProvider?() else {
            return
        }
        prepareCapture(in: host, hasFullAccess: true)
        guard let capture = Self.sharedCapture else { return }
        if let cap = capture.capability, (!cap.hasGetUserMedia || !cap.hasAudioContext) {
            return
        }

        Self.allowHapticsWhileRecording()
        armedCaptureStarted = false
        wavWriter?.abortAndDelete()
        wavWriter = nil
        stopLiveTranscriber()
        liveSettledText = ""
        liveVolatileText = ""
        bridge.clearLivePreviewText()
        recordingStartedAt = nil
        setPhase(.armed)
        wireCaptureEvents(capture)
        capture.start(voiceIsolation: true)
    }

    func discardArmedCapture() {
        guard phase == .armed else { return }
        armedCaptureStarted = false
        recordingStartedAt = nil
        Self.sharedCapture?.stop(discardPendingBuffer: true)
        stopLiveTranscriber()
        wavWriter?.abortAndDelete()
        wavWriter = nil
        liveLevel = 0
        liveSettledText = ""
        liveVolatileText = ""
        setPhase(.idle)
    }

    func handleMicTap(hasFullAccess: Bool) {
        switch phase {
        case .armed:
            commitArmedCapture()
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
        switch phase {
        case .armed:
            commitArmedCapture()
        case .idle:
            startDictation(hasFullAccess: hasFullAccess)
        case .starting, .recording, .transcribing, .translating:
            break
        }
    }

    private func commitArmedCapture() {
        guard phase == .armed else { return }
        dismissBanner()
        clearUndo()
        setPhase(Phase.localStartup(hasAudio: armedCaptureStarted))
        if !armedCaptureStarted { armLocalStartWatchdog() }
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
        case .starting, .armed:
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
        stopTimeout?.cancel()
        stopTimeout = nil
        armedCaptureStarted = false
        recordingStartedAt = nil

        if awaitingWarmAck || phase == .recording(viaWarmHost: true) {
            KeyboardDarwinNotification.post(KeyboardDarwinNotification.cancelDictation)
        }
        awaitingWarmAck = false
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
        bridge.clearLivePreviewText()
        setPhase(.idle)
    }

    func openKeyboardSetupInHostApp() {
        guard let url = URL(string: "harness://keyboard") else { return }
        _ = ContainingAppOpener.openURL(url, from: responderProvider?())
    }

    func openDictateInHostApp() {
        guard let url = URL(string: "harness://dictate") else { return }
        if !ContainingAppOpener.openURL(url, from: responderProvider?()) {
            showBanner("Open CodeGraff app to dictate", action: .dismiss, autoDismissAfter: 8)
        }
    }

    private func startDictation(hasFullAccess: Bool) {
        dismissBanner()
        clearUndo()
        liveSettledText = ""
        liveVolatileText = ""
        bridge.clearLivePreviewText()
        recordingStartedAt = nil
        Self.allowHapticsWhileRecording()

        guard hasFullAccess else {
            showBanner("Allow Full Access to dictate · Open CodeGraff", action: .openKeyboardSetup, autoDismissAfter: 8)
            return
        }

        if bridge.canStartWarmCapture() {
            isWarmHostReady = true
            awaitingWarmAck = true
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
            guard await Phase.watchdogExpired(after: Self.warmAckTimeout), !Task.isCancelled else { return }
            self?.retryLocally()
        }
    }

    private func retryLocally() {
        guard awaitingWarmAck, phase == .starting else { return }
        awaitingWarmAck = false
        warmWatchdogTask?.cancel()
        pollTask?.cancel()
        pollTask = nil
        isWarmHostReady = false
        KeyboardDarwinNotification.post(KeyboardDarwinNotification.cancelDictation)
        startInKeyboardCapture()
    }

    private func startInKeyboardCapture() {
        guard Self.isMicrophoneAllowed else {
            showBanner("Allow microphone in CodeGraff", action: .openKeyboardSetup, autoDismissAfter: 8)
            setPhase(.idle)
            return
        }
        guard hasMemoryToStart else {
            showBanner("Low memory — tap to dictate in CodeGraff", action: .openDictateInApp, autoDismissAfter: 8)
            setPhase(.idle)
            return
        }
        guard let host = hostView ?? hostViewProvider?() else {
            setPhase(.idle)
            openDictateInHostApp()
            return
        }
        prepareCapture(in: host, hasFullAccess: true)
        guard let capture = Self.sharedCapture else {
            setPhase(.idle)
            openDictateInHostApp()
            return
        }

        if let cap = capture.capability, (!cap.hasGetUserMedia || !cap.hasAudioContext) {
            showBanner("Lockdown Mode blocks mic — tap for CodeGraff", action: .openDictateInApp, autoDismissAfter: 8)
            setPhase(.idle)
            return
        }

        wavWriter?.abortAndDelete()
        wavWriter = nil
        stopLiveTranscriber()
        armedCaptureStarted = false
        setPhase(.starting)
        wireCaptureEvents(capture)
        capture.start(voiceIsolation: true)
        armLocalStartWatchdog()
    }

    private func armLocalStartWatchdog() {
        startWatchdogTask?.cancel()
        startWatchdogTask = Task { @MainActor [weak self] in
            guard await Phase.watchdogExpired(after: .seconds(4.5)), !Task.isCancelled,
                  let self, self.phase == .starting, !self.awaitingWarmAck else { return }
            self.cancel()
            self.evictCaptureOnMemoryWarning()
            self.showBanner("Microphone didn’t start — tap to dictate in CodeGraff", action: .openDictateInApp, autoDismissAfter: 8)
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
            if !cap.hasGetUserMedia || !cap.hasAudioContext, phase == .starting || phase == .armed {
                startWatchdogTask?.cancel()
                showBanner("Mic blocked here — tap to open CodeGraff", action: .openDictateInApp, autoDismissAfter: 8)
                setPhase(.idle)
            }
        case .started(let sampleRate, _, _):
            guard !awaitingWarmAck, phase == .armed || phase == .starting else { return }
            Self.allowHapticsWhileRecording()
            let wavURL = KeyboardAppGroup.tempAudioDirectory
                .appendingPathComponent("take-\(UUID().uuidString.lowercased()).wav")
            do {
                wavWriter = try StreamingWavFileWriter(url: wavURL, sampleRate: Int(sampleRate.rounded()))
            } catch {
                wavWriter = nil
                Self.sharedCapture?.stop(discardPendingBuffer: true)
                showBanner(error.localizedDescription, action: .dismiss, autoDismissAfter: 6)
                setPhase(.idle)
                return
            }
            startLiveTranscriberIfInstalled(sampleRate: sampleRate)

        case .samples(let pcm, let peak):
            guard !pcm.isEmpty, let writer = wavWriter else { return }
            if phase == .armed || (phase == .starting && !awaitingWarmAck) {
                startWatchdogTask?.cancel()
                startWatchdogTask = nil
                if recordingStartedAt == nil { recordingStartedAt = Date().timeIntervalSince1970 }
                if phase == .armed { armedCaptureStarted = true }
                else { setPhase(Phase.localStartup(hasAudio: true)) }
            }
            let preview = phase.appendLocalSamples(to: writer, pcm16Data: pcm, peak: peak)
            guard preview || (phase == .transcribing && stopContinuation != nil) else { return }
            if #available(iOS 26.0, *) {
                if let liveTranscriber {
                    liveTranscriber.append(pcm)
                } else if pendingPreview.count + pcm.count <= writer.sampleRate * 2 {
                    pendingPreview.append(pcm)
                }
            }
            if case .recording(viaWarmHost: false) = phase {
                let dbLevel = max(0, min(1, (20 * log10(max(Double(peak), 1e-5)) + 50) / 40))
                liveLevel = liveLevel * 0.45 + dbLevel * 0.55
                onStateChanged?()
            }

        case .stopped:
            guard let cont = stopContinuation else { return }
            stopContinuation = nil
            stopTimeout?.cancel()
            flushedBytes = wavWriter?.pcmByteCount ?? 0
            finishFinalizingWav(into: cont)

        case .failed(let message):
            startWatchdogTask?.cancel()
            startWatchdogTask = nil
            let wasStarting = phase == .starting
            let wasArmed = phase == .armed
            armedCaptureStarted = false
            stopLiveTranscriber()
            wavWriter?.abortAndDelete()
            wavWriter = nil
            liveLevel = 0
            if let cont = stopContinuation {
                stopContinuation = nil
                cont.resume(throwing: KeyboardWebCapture.CaptureErrorMessage(message))
            } else {
                setPhase(.idle)
                if wasArmed { return }
                if message.localizedCaseInsensitiveContains("NotAllowedError")
                    || message.localizedCaseInsensitiveContains("Permission")
                    || message.localizedCaseInsensitiveContains("denied") {
                    showBanner("Allow Microphone in CodeGraff", action: .openKeyboardSetup, autoDismissAfter: 8)
                } else if wasStarting {
                    openDictateInHostApp()
                } else {
                    showBanner(message, action: .openDictateInApp, autoDismissAfter: 8)
                }
            }

        case .processTerminated:
            Self.sharedCapture = nil
            armedCaptureStarted = false
            if let cont = stopContinuation {
                stopContinuation = nil
                finishFinalizingWav(into: cont)
            } else if phase.isUIActive {
                stopLiveTranscriber()
                wavWriter?.abortAndDelete()
                wavWriter = nil
                setPhase(.idle)
                showBanner("Microphone restarted — tap to dictate", action: .dismiss, autoDismissAfter: 6)
            } else if phase == .armed {
                setPhase(.idle)
            }
        }
    }

    private func startLiveTranscriberIfInstalled(sampleRate: Double) {
        guard #available(iOS 26.0, *), let writer = wavWriter else { return }
        Task { @MainActor [weak self, weak writer] in
            guard let self,
                  let resolved = await KeyboardSpeech.resolveLocale(),
                  resolved.isInstalled, let writer, self.wavWriter === writer,
                  self.phase == .recording(viaWarmHost: false) || self.phase == .armed || self.phase == .starting else {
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
                if case .recording(viaWarmHost: false) = self.phase {
                    self.onStateChanged?()
                }
            }
            self.liveTranscriber = live
            live?.append(self.pendingPreview)
            self.pendingPreview.removeAll()
        }
    }

    private func stopLiveTranscriber() {
        pendingPreview.removeAll()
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
                bridge.lastEmptyDictationAt = Date().timeIntervalSince1970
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
        let capturedLiveFallback = liveSettledText
        flushedBytes = 0
        stopTask?.cancel()
        stopTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let wavURL = try await self.stopWebCaptureAndFinalizeWav()
                defer { try? FileManager.default.removeItem(at: wavURL) }
                let hints = DictationTextFormatter.parseReplacements(self.settings.replacements)
                    .map(\.to)
                    .filter { !$0.isEmpty }
                // Always recognize the complete recording with its vocabulary hints.
                // Only use the independent live stream if file recognition failed.
                var streamFinal: String?
                if #available(iOS 26.0, *), self.flushedBytes > 0 {
                    streamFinal = await self.liveTranscriber?.finishIfComplete(expectedBytes: self.flushedBytes)
                }
                guard !Task.isCancelled else { return }
                self.stopLiveTranscriber()
                let raw = try await Phase.recognize(settled: capturedLiveFallback, primary: {
                    try await KeyboardSpeech.transcribeFile(at: wavURL, hints: hints)
                }, retry: { streamFinal ?? "" })
                guard !Task.isCancelled else { return }
                await self.deliverRawText(raw, modelLabel: "Apple Speech", alreadyTranslated: false)
            } catch let speechError as KeyboardSpeech.SpeechError {
                guard !Task.isCancelled else { return }
                self.stopLiveTranscriber()
                self.liveLevel = 0
                self.recordingStartedAt = nil
                self.setPhase(.idle)
                switch speechError {
                case .modelNotInstalled, .noLocale:
                    self.showBanner(speechError.localizedDescription, action: .openDictateInApp, autoDismissAfter: 8)
                case .empty:
                    self.bridge.lastEmptyDictationAt = Date().timeIntervalSince1970
                    self.showBanner(speechError.localizedDescription, action: .dismiss, autoDismissAfter: 5)
                case .failed:
                    self.showBanner(speechError.localizedDescription, action: .dismiss, autoDismissAfter: 6)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.stopLiveTranscriber()
                self.liveLevel = 0
                self.recordingStartedAt = nil
                self.setPhase(.idle)
                self.showBanner(error.localizedDescription, action: .openDictateInApp, autoDismissAfter: 8)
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
            stopTimeout?.cancel()
            stopTimeout = Task { @MainActor [weak self] in
                guard await Phase.watchdogExpired(after: .milliseconds(450)), !Task.isCancelled else { return }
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
                let nextLevel = self.bridge.liveLevel
                let nextSettled = self.bridge.liveSettledText
                let nextVolatile = self.bridge.liveVolatileText
                let previewChanged = nextSettled != self.liveSettledText || nextVolatile != self.liveVolatileText
                self.liveLevel = nextLevel
                if previewChanged {
                    self.liveSettledText = nextSettled
                    self.liveVolatileText = nextVolatile
                }
                self.consumePendingTranscriptIfAny()
                self.syncStateFromWarmHost()
                if previewChanged {
                    self.onStateChanged?()
                }
                if !self.phase.isUIActive {
                    return
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func syncStateFromWarmHost() {
        isWarmHostReady = bridge.canStartWarmCapture()
        // A delayed host notification must not take over a local retry.
        guard pollTask != nil else { return }
        switch bridge.state {
        case .recording:
            awaitingWarmAck = false
            warmWatchdogTask?.cancel()
            warmWatchdogTask = nil
            if recordingStartedAt == nil {
                recordingStartedAt = Date().timeIntervalSince1970
            }
            if phase == .starting || phase == .recording(viaWarmHost: true) {
                setPhase(.recording(viaWarmHost: true))
            }
        case .transcribing:
            awaitingWarmAck = false
            warmWatchdogTask?.cancel()
            if phase.isUIActive {
                setPhase(.transcribing)
            }
        case .error(let msg):
            if awaitingWarmAck {
                retryLocally()
                return
            }
            awaitingWarmAck = false
            pollTask?.cancel()
            pollTask = nil
            warmWatchdogTask?.cancel()
            if phase.isUIActive {
                liveLevel = 0
                recordingStartedAt = nil
                setPhase(.idle)
                showBanner(
                    msg,
                    action: msg.localizedCaseInsensitiveContains("Microphone") ? .openDictateInApp : .dismiss,
                    autoDismissAfter: 8
                )
            }
        case .idle, .warmReady:
            if phase == .recording(viaWarmHost: true) {
                cancel()
                showBanner("Microphone stopped — tap to retry", action: .dismiss, autoDismissAfter: 6)
            }
        }
    }

    func consumePendingTranscriptIfAny() {
        guard keyboardVisible, onInsertText != nil, deliveringPendingID == nil,
              phase == .idle || pollTask != nil, let item = bridge.peekPendingTranscript() else { return }
        deliveringPendingID = item.id
        awaitingWarmAck = false
        warmWatchdogTask?.cancel()
        pollTask?.cancel()
        pollTask = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.deliveringPendingID = nil }
            let alreadyTranslated = item.translatedTarget != nil
            await self.deliverRawText(
                item.text,
                modelLabel: "Cohere",
                alreadyTranslated: alreadyTranslated,
                originalRaw: item.rawText,
                pendingID: item.id
            )
        }
    }

    private func deliverRawText(
        _ raw: String,
        modelLabel: String,
        alreadyTranslated: Bool,
        originalRaw: String? = nil,
        pendingID: String? = nil
    ) async {
        settings = bridge.settings
        let tidied = DictationTextFormatter.tidy(raw)
        guard !tidied.isEmpty else {
            liveLevel = 0
            liveSettledText = ""
            liveVolatileText = ""
            bridge.clearLivePreviewText()
            recordingStartedAt = nil
            bridge.lastEmptyDictationAt = Date().timeIntervalSince1970
            setPhase(.idle)
            showBanner("Didn't catch anything.", action: .dismiss, autoDismissAfter: 5)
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
                showBanner("Download \(targetName) pack in CodeGraff", action: .openKeyboardSetup, autoDismissAfter: 8)
            case .failed:
                showBanner("Translation unavailable", action: .dismiss, autoDismissAfter: 6)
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

        let duration = max(0.4, Date().timeIntervalSince1970 - (recordingStartedAt ?? Date().timeIntervalSince1970))
        recordingStartedAt = nil
        liveLevel = 0
        liveSettledText = ""
        liveVolatileText = ""
        bridge.clearLivePreviewText()
        guard !formatted.isEmpty else {
            setPhase(.idle)
            return
        }

        guard !Task.isCancelled, let onInsertText else { return }
        if let pendingID, bridge.takePendingTranscript(id: pendingID, keyboardVisible: keyboardVisible) == nil {
            setPhase(.idle)
            return
        }
        lastUndo = DictationUndo(text: formatted, before: before, after: after)
        onInsertText(formatted)
        bridge.successfulDictationCount += 1

        let wordCount = formatted.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        KeyboardStatsStore.shared.recordDictation(
            words: wordCount,
            durationSeconds: duration,
            translated: targetBadge != nil
        )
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

    private func showBanner(_ message: String, action: BannerAction, autoDismissAfter seconds: TimeInterval? = nil) {
        bannerTimeoutTask?.cancel()
        bannerTimeoutTask = nil
        bannerMessage = message
        bannerAction = action
        onStateChanged?()

        guard let seconds, seconds > 0 else { return }
        bannerTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.bannerMessage == message else { return }
            self.dismissBanner()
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
        stopTimeout?.cancel()
        bannerTimeoutTask?.cancel()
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
