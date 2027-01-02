// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import os
import UIKit

@MainActor
final class KeyboardViewController: UIInputViewController {
    private let dictation = KeyboardLocalDictation()
    private var fullKeyboardView: FullKeyboardView?
    private var heightConstraint: NSLayoutConstraint?
    private var presenceTimer: Timer?

    private var launchSignpost: OSSignpostIntervalState?
    private var launchStartedAt: CFTimeInterval = 0

    override func loadView() {
        launchStartedAt = CACurrentMediaTime()
        launchSignpost = KeyboardLatency.begin(.launch)
        let root = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
        root.allowsSelfSizing = true
        self.inputView = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        dictation.onInsertText = { [weak self] text in
            guard let self else { return }
            self.textDocumentProxy.insertText(text)
            self.fullKeyboardView?.textContextDidChange()
        }
        dictation.beforeCursorProvider = { [weak self] in
            self?.textDocumentProxy.documentContextBeforeInput
        }
        dictation.afterCursorProvider = { [weak self] in
            self?.textDocumentProxy.documentContextAfterInput
        }
        dictation.responderProvider = { [weak self] in
            self
        }
        dictation.hostViewProvider = { [weak self] in
            self?.view
        }

        let keyboardView = FullKeyboardView(
            dictation: dictation,
            textTargetProvider: { [weak self] in
                if let proxy = self?.textDocumentProxy {
                    return DocumentProxyTextTarget(proxy: proxy)
                }
                return NoOpTextTarget()
            }
        )
        keyboardView.translatesAutoresizingMaskIntoConstraints = false
        keyboardView.globeButton.addTarget(
            self,
            action: #selector(handleInputModeList(from:with:)),
            for: .allTouchEvents
        )

        keyboardView.onInsertText = { [weak self] ch in
            guard let self, let keyboardView = self.fullKeyboardView else { return }
            self.textDocumentProxy.insertText(ch)
            keyboardView.syncShiftToHost(insertedText: ch)
        }
        keyboardView.onDeleteBackward = { [weak self] in
            guard let self else { return }
            self.textDocumentProxy.deleteBackward()
            self.fullKeyboardView?.syncShiftToHost()
        }
        keyboardView.onSpace = { [weak self] in
            guard let self, let keyboardView = self.fullKeyboardView else { return }
            let proxy = self.textDocumentProxy
            var next = keyboardView.model
            let action = next.handleSpace(
                beforeCursor: proxy.documentContextBeforeInput,
                now: Date().timeIntervalSince1970,
                autocapitalizationType: proxy.autocapitalizationType
            )
            switch action {
            case .insert(let s):
                proxy.insertText(s)
            case .replaceTrailingSpaceWithPeriodAndSpace:
                proxy.deleteBackward()
                proxy.insertText(". ")
                keyboardView.recordDoubleSpacePeriodApplied(anchor: proxy.documentContextBeforeInput)
            }
            keyboardView.syncShiftToHost(next)
        }
        keyboardView.onReturn = { [weak self] in
            guard let self, let keyboardView = self.fullKeyboardView else { return }
            self.textDocumentProxy.insertText("\n")
            var next = keyboardView.model
            next.handleReturn()
            keyboardView.syncShiftToHost(next)
        }
        keyboardView.onRequestNextKeyboard = { [weak self] in
            self?.advanceToNextInputMode()
        }

        view.addSubview(keyboardView)
        let height = view.heightAnchor.constraint(equalToConstant: preferredKeyboardHeight())
        height.priority = .required
        NSLayoutConstraint.activate([
            keyboardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboardView.topAnchor.constraint(equalTo: view.topAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
        self.heightConstraint = height
        self.fullKeyboardView = keyboardView

        KeyboardBridge.shared.reportFullAccess(hasFullAccess)
        dictation.prepareCapture(in: view, hasFullAccess: hasFullAccess)
        loadSupplementaryLexicon()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        KeyboardBridge.shared.recordKeyboardShown(hasFullAccess: hasFullAccess)
        dictation.prepareCapture(in: view, hasFullAccess: hasFullAccess)
        dictation.refreshFromBridge(hasFullAccess: hasFullAccess)
        heightConstraint?.constant = preferredKeyboardHeight()
        refreshHostEnvironment()
        fullKeyboardView?.syncShiftToHost()
        fullKeyboardView?.beginTypingSession()
        fullKeyboardView?.prepareHaptics()
        fullKeyboardView?.refreshDictationUI()
        startPresenceHeartbeat()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        dictation.keyboardVisible = true
        dictation.consumePendingTranscriptIfAny()
        if let launchSignpost {
            KeyboardLatency.end(.launch, launchSignpost)
            self.launchSignpost = nil
            KeyboardLatency.logLaunch(
                durationMs: (CACurrentMediaTime() - launchStartedAt) * 1000,
                availableMemoryBytes: KeyboardLatency.availableMemoryBytes()
            )
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        dictation.keyboardVisible = false
        if dictation.phase == .armed || dictation.phase == .starting {
            dictation.cancel()
        }
        stopPresenceHeartbeat()
        KeyboardBridge.shared.recordKeyboardHidden()
        KeyboardStatsStore.shared.flush()
        fullKeyboardView?.flushLearning()
        fullKeyboardView?.tearDownHaptics()
        dictation.detachCapture()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        dictation.evictCaptureOnMemoryWarning()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // The window's screen may not yet be available during viewDidLoad/viewWillAppear.
        updateKeyboardGeometry()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.updateKeyboardGeometry(invalidateLayout: true)
        }, completion: { [weak self] _ in
            // The scene screen's bounds may not settle until the transition completes.
            self?.updateKeyboardGeometry(invalidateLayout: true)
        })
    }

    private func updateKeyboardGeometry(invalidateLayout: Bool = false) {
        let preferredHeight = preferredKeyboardHeight()
        if let heightConstraint, heightConstraint.constant != preferredHeight {
            heightConstraint.constant = preferredHeight
            fullKeyboardView?.setNeedsLayout()
        } else if invalidateLayout {
            fullKeyboardView?.setNeedsLayout()
        }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        refreshHostEnvironment()
        fullKeyboardView?.textContextDidChange()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        super.selectionDidChange(textInput)
        fullKeyboardView?.syncShiftToHost()
    }

    private func refreshHostEnvironment() {
        guard let fullKeyboardView else { return }
        fullKeyboardView.hasFullAccess = hasFullAccess
        fullKeyboardView.needsInputModeSwitchKey = needsInputModeSwitchKey
        fullKeyboardView.returnKeyType = textDocumentProxy.returnKeyType ?? .default
        fullKeyboardView.enablesReturnKeyAutomatically = textDocumentProxy.enablesReturnKeyAutomatically ?? false
        fullKeyboardView.hasDocumentText = textDocumentProxy.hasText
        fullKeyboardView.keyboardType = textDocumentProxy.keyboardType ?? .default
        fullKeyboardView.autocorrectionType = textDocumentProxy.autocorrectionType ?? .default
        fullKeyboardView.isSecureTextEntry = textDocumentProxy.isSecureTextEntry ?? false
        fullKeyboardView.smartQuotesType = textDocumentProxy.smartQuotesType ?? .default
        fullKeyboardView.smartDashesType = textDocumentProxy.smartDashesType ?? .default
    }

    private func loadSupplementaryLexicon() {
        Task { [weak self] in
            guard let self else { return }
            let lexicon = await self.requestSupplementaryLexicon()
            var terms: [String] = []
            var shortcuts: [String: String] = [:]
            for entry in lexicon.entries {
                if !entry.userInput.isEmpty && entry.userInput != entry.documentText {
                    shortcuts[entry.userInput] = entry.documentText
                }
                if !entry.documentText.isEmpty {
                    terms.append(entry.documentText)
                }
            }
            self.fullKeyboardView?.updateSupplementaryLexicon(terms: terms, shortcuts: shortcuts)
        }
    }

    private func startPresenceHeartbeat() {
        stopPresenceHeartbeat()
        presenceTimer = Timer.scheduledTimer(withTimeInterval: 4.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                KeyboardBridge.shared.heartbeatKeyboardPresence(hasFullAccess: self.hasFullAccess)
            }
        }
    }

    private func stopPresenceHeartbeat() {
        presenceTimer?.invalidate()
        presenceTimer = nil
    }

    private func preferredKeyboardHeight() -> CGFloat {
        let screenSize = view.window?.windowScene?.screen.bounds.size ?? .zero
        return KeyboardPlaneLayout.preferredHeight(
            isCompactHeight: view.traitCollection.verticalSizeClass == .compact,
            screenHeight: screenSize.height,
            isPad: view.traitCollection.userInterfaceIdiom == .pad,
            showsNumberRow: dictation.settings.numberRowEnabled,
            screenWidth: screenSize.width
        )
    }

    deinit {
        presenceTimer?.invalidate()
    }
}

@MainActor
private final class NoOpTextTarget: KeyboardTextEditingTarget {
    var documentContextBeforeInput: String? { nil }
    var documentContextAfterInput: String? { nil }
    var selectedText: String? { nil }
    func insertText(_ text: String) {}
    func deleteBackward() {}
    func adjustTextPosition(byCharacterOffset offset: Int) {}
}
