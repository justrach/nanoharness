// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

@MainActor
final class KeyboardViewController: UIInputViewController {
    private var model = FullKeyboardModel()
    private let dictation = KeyboardLocalDictation()
    private var fullKeyboardView: FullKeyboardView?
    private var heightConstraint: NSLayoutConstraint?
    private var presenceTimer: Timer?

    override func loadView() {
        let root = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
        root.allowsSelfSizing = true
        self.inputView = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        dictation.onInsertText = { [weak self] text in
            guard let self else { return }
            self.textDocumentProxy.insertText(text)
            self.syncShift()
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
            initialModel: model,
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
            guard let self else { return }
            self.textDocumentProxy.insertText(ch)
            var next = keyboardView.model
            next.didInsertCharacter(ch)
            self.model = next
            keyboardView.model = next
            self.syncShift()
        }
        keyboardView.onDeleteBackward = { [weak self] in
            guard let self else { return }
            self.textDocumentProxy.deleteBackward()
            self.syncShift()
        }
        keyboardView.onSpace = { [weak self] in
            guard let self else { return }
            var next = keyboardView.model
            let action = next.handleSpace(
                beforeCursor: self.textDocumentProxy.documentContextBeforeInput,
                now: Date().timeIntervalSince1970
            )
            switch action {
            case .insert(let s):
                self.textDocumentProxy.insertText(s)
            case .replaceTrailingSpaceWithPeriodAndSpace:
                self.textDocumentProxy.deleteBackward()
                self.textDocumentProxy.insertText(". ")
                keyboardView.recordDoubleSpacePeriodApplied(
                    anchor: self.textDocumentProxy.documentContextBeforeInput
                )
            }
            self.model = next
            keyboardView.model = next
            self.syncShift()
        }
        keyboardView.onReturn = { [weak self] in
            guard let self else { return }
            self.textDocumentProxy.insertText("\n")
            var next = keyboardView.model
            next.handleReturn()
            self.model = next
            keyboardView.model = next
            self.syncShift()
        }
        keyboardView.onRequestNextKeyboard = { [weak self] in
            self?.advanceToNextInputMode()
        }
        keyboardView.onModelChanged = { [weak self] updated in
            self?.model = updated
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
        syncShift()
        fullKeyboardView?.beginTypingSession()
        fullKeyboardView?.prepareHaptics()
        fullKeyboardView?.refreshDictationUI()
        startPresenceHeartbeat()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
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

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self else { return }
            self.heightConstraint?.constant = self.preferredKeyboardHeight()
            self.fullKeyboardView?.setNeedsLayout()
        }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        dictation.consumePendingTranscriptIfAny()
        refreshHostEnvironment()
        syncShift()
        fullKeyboardView?.textContextDidChange()
    }

    private func syncShift() {
        var next = fullKeyboardView?.model ?? model
        next.syncShiftToContext(beforeCursor: textDocumentProxy.documentContextBeforeInput)
        model = next
        fullKeyboardView?.model = next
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
        let isCompact = traitCollection.verticalSizeClass == .compact
        let base: CGFloat = isCompact ? 214 : ((view.window?.windowScene?.screen.bounds.height ?? 852 >= 900) ? 278 : 268)
        let extraNumberRow: CGFloat = dictation.settings.numberRowEnabled ? (isCompact ? 32 : 38) : 0
        return base + extraNumberRow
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
