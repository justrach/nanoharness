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
    }

    private(set) var phase: Phase = .idle
    private(set) var settings: KeyboardDictationSettings
    private(set) var liveLevel: Double = 0
    private(set) var bannerMessage: String?
    private(set) var showOpenSettingsAction = false
    private(set) var isWarmHostReady = false

    @ObservationIgnored var onInsertText: ((String) -> Void)?
    @ObservationIgnored var beforeCursorProvider: (() -> String?)?
    @ObservationIgnored var responderProvider: (() -> UIResponder?)?

    @ObservationIgnored private let bridge: KeyboardBridge
    @ObservationIgnored private let webCapture = KeyboardWebCapture()
    @ObservationIgnored private var darwinToken: UUID?
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    init(bridge: KeyboardBridge = .shared) {
        self.bridge = bridge
        self.settings = bridge.settings
        self.isWarmHostReady = bridge.isWarmActive()
        webCapture.onLevel = { [weak self] lv in
            self?.liveLevel = lv
        }
        startObservingBridge()
    }

    func refreshFromBridge(hasFullAccess: Bool) {
        bridge.lastObservedFullAccess = hasFullAccess
        bridge.lastKeyboardSeenAt = Date().timeIntervalSince1970
        settings = bridge.settings
        isWarmHostReady = bridge.isWarmActive()
        consumePendingTranscriptIfAny()
    }

    func toggleTranslate() {
        bridge.updateSettings { $0.translateEnabled.toggle() }
        settings = bridge.settings
    }

    func cycleTranslateTarget() {
        let targets = TranslationTarget.all
        let currentCode = settings.translateTargetCode
        let nextIndex = ((targets.firstIndex { $0.code.caseInsensitiveCompare(currentCode) == .orderedSame } ?? 1) + 1) % targets.count
        let next = targets[nextIndex]
        bridge.updateSettings {
            $0.translateEnabled = true
            $0.translateTargetCode = next.code
        }
        settings = bridge.settings
    }

    func dismissBanner() {
        bannerMessage = nil
        showOpenSettingsAction = false
    }

    func handleMicTap(hasFullAccess: Bool) {
        switch phase {
        case .recording(let viaWarmHost):
            if viaWarmHost {
                phase = .transcribing
                KeyboardDarwinNotification.post(KeyboardDarwinNotification.stopDictation)
            } else {
                stopLocalCaptureAndTranscribe()
            }
        case .starting, .transcribing, .translating:
            return
        case .idle:
            startDictation(hasFullAccess: hasFullAccess)
        }
    }

    func cancel() {
        if case .recording(let viaWarmHost) = phase, viaWarmHost {
            KeyboardDarwinNotification.post(KeyboardDarwinNotification.cancelDictation)
        }
        webCapture.cancel()
        pollTask?.cancel()
        pollTask = nil
        liveLevel = 0
        phase = .idle
    }

    func openKeyboardSetupInHostApp() {
        guard let url = URL(string: "harness://keyboard") else { return }
        _ = ContainingAppOpener.openURL(url, from: responderProvider?())
    }

    private func startDictation(hasFullAccess: Bool) {
        dismissBanner()
        guard hasFullAccess else {
            bannerMessage = "Enable Allow Full Access for voice"
            showOpenSettingsAction = true
            return
        }

        // Path A: if CodeGraff app holds a warm background audio session, keep the user right inside the app!
        if bridge.isWarmActive() {
            isWarmHostReady = true
            phase = .recording(viaWarmHost: true)
            KeyboardDarwinNotification.post(KeyboardDarwinNotification.startDictation)
            startWarmPolling()
            return
        }

        // Path B: try in-keyboard WKWebView + SpeechAnalyzer capture first (zero app switch!).
        phase = .starting
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await webCapture.start()
                if case .starting = phase {
                    phase = .recording(viaWarmHost: false)
                }
            } catch {
                phase = .idle
                // Path C: launch CodeGraff briefly to activate background audio & warm Cohere session.
                if let url = URL(string: "harness://dictate") {
                    if !ContainingAppOpener.openURL(url, from: responderProvider?()) {
                        bannerMessage = error.localizedDescription
                    }
                } else {
                    bannerMessage = error.localizedDescription
                }
            }
        }
    }

    private func stopLocalCaptureAndTranscribe() {
        phase = .transcribing
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let wavURL = try await webCapture.stop()
                defer { try? FileManager.default.removeItem(at: wavURL) }
                let raw = try await KeyboardSpeech.transcribeFile(at: wavURL)
                await deliverRawText(raw, modelLabel: "Apple Speech", alreadyTranslated: false)
            } catch {
                phase = .idle
                liveLevel = 0
                bannerMessage = "Didn't catch anything."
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
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }

    private func syncStateFromWarmHost() {
        isWarmHostReady = bridge.isWarmActive()
        switch bridge.state {
        case .recording:
            if case .idle = phase {} else {
                phase = .recording(viaWarmHost: true)
            }
        case .transcribing:
            phase = .transcribing
        case .error(let msg):
            if case .idle = phase {} else {
                phase = .idle
                liveLevel = 0
                bannerMessage = msg
            }
        case .idle, .warmReady:
            break
        }
    }

    func consumePendingTranscriptIfAny() {
        guard let item = bridge.consumePendingTranscript() else { return }
        pollTask?.cancel()
        pollTask = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            let alreadyTranslated = item.translatedTarget != nil
            await deliverRawText(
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
            phase = .idle
            liveLevel = 0
            bannerMessage = "Didn't catch anything."
            return
        }

        let rules = DictationTextFormatter.parseReplacements(settings.replacements)
        var working = DictationTextFormatter.applyReplacements(tidied, rules: rules)
        var targetBadge: String?

        if settings.translateEnabled && !alreadyTranslated {
            phase = .translating
            switch await DictationTranslation.translateIfInstalled(working, targetCode: settings.translateTargetCode) {
            case .translated(let out):
                working = out
                targetBadge = settings.translateTargetCode
            case .unchanged(let same):
                working = same
            case .packNotInstalled(_, let tgt):
                let targetName = TranslationTarget.find(code: tgt).shortCode
                bannerMessage = "Download \(targetName) pack in CodeGraff"
                showOpenSettingsAction = true
            case .failed:
                bannerMessage = "Translation unavailable"
            }
        } else if let tgt = originalRaw, !tgt.isEmpty, settings.translateEnabled {
            targetBadge = settings.translateTargetCode
        }

        let formatted = DictationTextFormatter.formatForInsertion(
            raw: working,
            settings: settings,
            beforeCursor: beforeCursorProvider?()
        )
        phase = .idle
        liveLevel = 0
        guard !formatted.isEmpty else { return }
        onInsertText?(formatted)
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

    deinit {
        if let darwinToken {
            KeyboardDarwinNotification.removeObserver(name: KeyboardDarwinNotification.resultUpdated, token: darwinToken)
        }
        pollTask?.cancel()
    }
}
