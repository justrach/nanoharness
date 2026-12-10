import SwiftUI
import UIKit

@MainActor
final class KeyboardViewController: UIInputViewController {
    private var model = FullKeyboardModel()
    private let dictation = KeyboardLocalDictation()
    private var hostingController: UIHostingController<KeyboardHostContainer>?
    private var heightConstraint: NSLayoutConstraint?

    override func viewDidLoad() {
        super.viewDidLoad()

        dictation.onInsertText = { [weak self] text in
            self?.textDocumentProxy.insertText(text)
            self?.syncShift()
        }
        dictation.beforeCursorProvider = { [weak self] in
            self?.textDocumentProxy.documentContextBeforeInput
        }
        dictation.responderProvider = { [weak self] in
            self
        }

        let container = KeyboardHostContainer(
            initialModel: model,
            dictation: dictation,
            hasFullAccess: hasFullAccess,
            needsInputModeSwitchKey: needsInputModeSwitchKey,
            returnKeyType: textDocumentProxy.returnKeyType ?? .default,
            onInsertText: { [weak self] ch in
                guard let self else { return }
                textDocumentProxy.insertText(ch)
                var next = hostingController?.rootView.model ?? model
                next.didInsertCharacter(ch)
                model = next
                hostingController?.rootView.model = next
                syncShift()
            },
            onDeleteBackward: { [weak self] in
                guard let self else { return }
                textDocumentProxy.deleteBackward()
                syncShift()
            },
            onSpace: { [weak self] in
                guard let self else { return }
                var next = hostingController?.rootView.model ?? model
                let action = next.handleSpace(
                    beforeCursor: textDocumentProxy.documentContextBeforeInput,
                    now: Date().timeIntervalSince1970
                )
                switch action {
                case .insert(let s):
                    textDocumentProxy.insertText(s)
                case .replaceTrailingSpaceWithPeriodAndSpace:
                    textDocumentProxy.deleteBackward()
                    textDocumentProxy.insertText(". ")
                }
                model = next
                hostingController?.rootView.model = next
            },
            onReturn: { [weak self] in
                self?.textDocumentProxy.insertText("\n")
                self?.syncShift()
            },
            onNextKeyboard: { [weak self] in
                self?.advanceToNextInputMode()
            }
        )

        let host = UIHostingController(rootView: container)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let height = view.heightAnchor.constraint(equalToConstant: preferredKeyboardHeight())
        height.priority = .required
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
        self.heightConstraint = height
        self.hostingController = host
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        heightConstraint?.constant = preferredKeyboardHeight()
        dictation.refreshFromBridge(hasFullAccess: hasFullAccess)
        refreshHostEnvironment()
        syncShift()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self else { return }
            self.heightConstraint?.constant = self.preferredKeyboardHeight()
        }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        dictation.consumePendingTranscriptIfAny()
        refreshHostEnvironment()
        syncShift()
    }

    private func syncShift() {
        var next = hostingController?.rootView.model ?? model
        next.syncShiftToContext(beforeCursor: textDocumentProxy.documentContextBeforeInput)
        model = next
        hostingController?.rootView.model = next
    }

    private func refreshHostEnvironment() {
        guard let host = hostingController else { return }
        host.rootView.hasFullAccess = hasFullAccess
        host.rootView.needsInputModeSwitchKey = needsInputModeSwitchKey
        host.rootView.returnKeyType = textDocumentProxy.returnKeyType ?? .default
    }

    private func preferredKeyboardHeight() -> CGFloat {
        traitCollection.verticalSizeClass == .compact ? 214 : 268
    }
}

private struct KeyboardHostContainer: View {
    @State var model: FullKeyboardModel
    let dictation: KeyboardLocalDictation
    var hasFullAccess: Bool
    var needsInputModeSwitchKey: Bool
    var returnKeyType: UIReturnKeyType

    let onInsertText: (String) -> Void
    let onDeleteBackward: () -> Void
    let onSpace: () -> Void
    let onReturn: () -> Void
    let onNextKeyboard: () -> Void

    init(
        initialModel: FullKeyboardModel,
        dictation: KeyboardLocalDictation,
        hasFullAccess: Bool,
        needsInputModeSwitchKey: Bool,
        returnKeyType: UIReturnKeyType,
        onInsertText: @escaping (String) -> Void,
        onDeleteBackward: @escaping () -> Void,
        onSpace: @escaping () -> Void,
        onReturn: @escaping () -> Void,
        onNextKeyboard: @escaping () -> Void
    ) {
        self._model = State(initialValue: initialModel)
        self.dictation = dictation
        self.hasFullAccess = hasFullAccess
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        self.returnKeyType = returnKeyType
        self.onInsertText = onInsertText
        self.onDeleteBackward = onDeleteBackward
        self.onSpace = onSpace
        self.onReturn = onReturn
        self.onNextKeyboard = onNextKeyboard
    }

    var body: some View {
        KeyboardInputView(
            model: $model,
            dictation: dictation,
            hasFullAccess: hasFullAccess,
            needsInputModeSwitchKey: needsInputModeSwitchKey,
            returnKeyType: returnKeyType,
            onInsertText: onInsertText,
            onDeleteBackward: onDeleteBackward,
            onSpace: onSpace,
            onReturn: onReturn,
            onNextKeyboard: onNextKeyboard
        )
    }
}
