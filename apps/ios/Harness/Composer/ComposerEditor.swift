import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A stable native editor keeps marked text, selection, and keyboard ownership
/// in one place. Sending commits and clears this same text storage synchronously.
@MainActor
final class ComposerEditorController: NSObject, UITextViewDelegate, UITextDropDelegate {
    weak var view: UITextView?
    let spelling = ComposerSpelling()
    var textChanged: (String) -> Void = { _ in }
    var focusChanged: (Bool) -> Void = { _ in }
    var onManualEdit: (() -> Void)?
    private var applying = false
    private var lastDimmedRange: NSRange?
    var attachmentDraft: AttachmentDraft?

    var selectedUTF16Offset: Int {
        view?.selectedRange.location ?? (view?.text.utf16.count ?? 0)
    }

    // UITextView owns a native drop interaction which wins over SwiftUI's
    // session-wide target. Route images to attachments, never into text storage.
    func textDroppableView(_ textDroppableView: UIView & UITextDroppable,
                           proposalForDrop drop: UITextDropRequest) -> UITextDropProposal {
        let providers = drop.dropSession.items.map(\.itemProvider)
        guard providers.contains(where: AttachmentDraft.supports), let attachmentDraft else {
            return drop.suggestedProposal
        }
        let proposal = UITextDropProposal(operation: attachmentDraft.canImport ? .copy : .cancel)
        proposal.dropPerformer = .delegate
        proposal.dropProgressMode = .custom
        return proposal
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable,
                           willPerformDrop drop: UITextDropRequest) {
        let providers = drop.dropSession.items.map(\.itemProvider)
        guard providers.contains(where: AttachmentDraft.supports) else { return }
        attachmentDraft?.targeted = false
        attachmentDraft?.receive(providers)
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable,
                           dropSessionDidUpdate session: UIDropSession) {
        attachmentDraft?.targeted = session.items.contains { AttachmentDraft.supports($0.itemProvider) }
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable,
                           dropSessionDidExit session: UIDropSession) {
        attachmentDraft?.targeted = false
    }

    func textDroppableView(_ textDroppableView: UIView & UITextDroppable,
                           dropSessionDidEnd session: UIDropSession) {
        attachmentDraft?.targeted = false
    }


    func commit() {
        guard let view else { return }
        applying = true
        view.unmarkText()
        applying = false
        textChanged(view.text)
    }

    func apply(text: String, selectedOffset: Int? = nil, dimmedRange: NSRange? = nil) {
        guard let view else { return }
        if view.text != text || dimmedRange != nil || selectedOffset != nil { spelling.clear() }
        let total = text.utf16.count
        if let dimmedRange {
            let loc = min(max(dimmedRange.location, 0), total)
            let len = min(max(dimmedRange.length, 0), total - loc)
            let clamped = NSRange(location: loc, length: len)
            if view.text == text && lastDimmedRange == clamped && selectedOffset == nil {
                return
            }
            let baseFont = view.font ?? Theme.sansUI(17)
            let baseColor = UIColor(Theme.text)
            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: baseColor,
            ]
            let attributed = NSMutableAttributedString(string: text, attributes: baseAttrs)
            if clamped.length > 0 {
                attributed.addAttribute(.foregroundColor, value: baseColor.withAlphaComponent(0.55), range: clamped)
            }
            applying = true
            view.unmarkText()
            view.attributedText = attributed
            view.typingAttributes = baseAttrs
            lastDimmedRange = clamped
            let targetCursor = min(max(selectedOffset ?? NSMaxRange(clamped), 0), total)
            view.selectedRange = NSRange(location: targetCursor, length: 0)
            view.invalidateIntrinsicContentSize()
            applying = false
            return
        }

        if view.text == text && lastDimmedRange == nil {
            if let selectedOffset {
                let targetCursor = min(max(selectedOffset, 0), total)
                if view.selectedRange.location != targetCursor || view.selectedRange.length != 0 {
                    view.selectedRange = NSRange(location: targetCursor, length: 0)
                }
            }
            return
        }

        applying = true
        view.unmarkText()
        lastDimmedRange = nil
        view.text = text
        let baseColor = UIColor(Theme.text)
        view.textColor = baseColor
        if let baseFont = view.font {
            view.typingAttributes = [.font: baseFont, .foregroundColor: baseColor]
        }
        let targetCursor = min(max(selectedOffset ?? total, 0), total)
        view.selectedRange = NSRange(location: targetCursor, length: 0)
        if text.isEmpty { view.undoManager?.removeAllActions() }
        view.invalidateIntrinsicContentSize()
        applying = false
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange,
                  replacementText text: String) -> Bool {
        if !applying { spelling.willChange(textView, range: range, replacement: text) }
        return true
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        if textView.selectedRange != NSRange(location: textView.textStorage.length, length: 0) {
            spelling.clear()
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !applying else { return }
        lastDimmedRange = nil
        spelling.changed(textView)
        textChanged(textView.text)
        onManualEdit?()
        textView.invalidateIntrinsicContentSize()
    }

    func textViewDidBeginEditing(_ textView: UITextView) { focusChanged(true) }
    func textViewDidEndEditing(_ textView: UITextView) {
        spelling.clear()
        focusChanged(false)
    }
}

final class ComposerTextView: UITextView {
    private var measured: (width: CGFloat, font: UIFont?, height: CGFloat)?

    /// Storage notifications also cover marked text, dictation and direct
    /// replacements that don't go through textViewDidChange.
    @objc fileprivate func invalidateMeasurement(_ notification: Notification) {
        measured = nil
    }

    func composerSize(width: CGFloat, maxLines: Int) -> CGSize {
        let line = font?.lineHeight ?? 22
        let height: CGFloat
        if let measured, measured.width == width, measured.font == font {
            height = measured.height
        } else {
            height = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            measured = (width, font, height)
        }
        return CGSize(width: width, height: ceil(min(max(line, height), line * CGFloat(maxLines))))
    }

    var modifiedSubmit: () -> Void = {}
    /// Pasted images go here instead of being dropped (a UITextView only
    /// pastes text); nil while attachments aren't allowed.
    var pasteImages: (([Data]) -> Void)?

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), pasteImages != nil, UIPasteboard.general.hasImages {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let pasteboard = UIPasteboard.general
        if let pasteImages, pasteboard.hasImages {
            let images = Self.imageData(from: pasteboard)
            if !images.isEmpty { pasteImages(images) }
            // Text copied alongside the image (a web page selection) still
            // lands in the box.
            if pasteboard.hasStrings { super.paste(sender) }
            return
        }
        super.paste(sender)
    }

    /// The original bytes of each copied image when a concrete format is on
    /// the pasteboard (screenshots are PNG, Photos copies JPEG/HEIC), else
    /// the decoded image re-encoded as PNG.
    static func imageData(from pasteboard: UIPasteboard) -> [Data] {
        let formats: [UTType] = [.png, .jpeg, .gif, .webP, .heic, .heif]
        var images: [Data] = []
        for index in 0..<pasteboard.numberOfItems {
            let item = IndexSet(integer: index)
            let types = pasteboard.types(forItemSet: item)?.first ?? []
            guard let format = formats.first(where: { types.contains($0.identifier) }),
                  let data = pasteboard.data(forPasteboardType: format.identifier,
                                             inItemSet: item)?.first else { continue }
            images.append(data)
        }
        if images.isEmpty {
            images = (pasteboard.images ?? []).compactMap { $0.pngData() }
        }
        return images
    }
    override var keyCommands: [UIKeyCommand]? {
        let command = UIKeyCommand(input: "\r", modifierFlags: .command,
                                   action: #selector(submitFromKeyboard))
        command.discoverabilityTitle = "Send message or advance queue"
        command.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [command]
    }
    @objc func submitFromKeyboard() { modifiedSubmit() }
}

struct ComposerEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let maxLines: Int
    let controller: ComposerEditorController
    var attachmentDraft: AttachmentDraft? = nil
    var dimmedRange: NSRange? = nil
    var onModifiedSubmit: () -> Void = {}
    var onPasteImages: (([Data]) -> Void)? = nil
    var onManualEdit: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeUIView(context: Context) -> ComposerTextView {
        Self.makeTextView(controller: controller)
    }

    /// The inline prompt's text view, as `makeUIView` builds it.
    static func makeTextView(controller: ComposerEditorController) -> ComposerTextView {
        let view = ComposerTextView()
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        NotificationCenter.default.addObserver(view, selector: #selector(ComposerTextView.invalidateMeasurement(_:)),
                                               name: NSTextStorage.didProcessEditingNotification, object: view.textStorage)
        view.showsVerticalScrollIndicator = false
        // A swipe down that starts in the prompt drags the keyboard away, as
        // in the Write sheet. Bouncing lets a short draft, which has nothing
        // to scroll, still carry the drag (#446).
        view.keyboardDismissMode = .interactive
        view.alwaysBounceVertical = true
        view.keyboardAppearance = .default
        view.accessibilityIdentifier = "composer-input"
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = controller
        view.textDropDelegate = controller
        controller.view = view
        return view
    }

    func updateUIView(_ view: ComposerTextView, context: Context) {
        view.modifiedSubmit = onModifiedSubmit
        view.pasteImages = onPasteImages
        controller.attachmentDraft = attachmentDraft
        controller.onManualEdit = onManualEdit
        controller.textChanged = { if text != $0 { text = $0 } }
        controller.focusChanged = { if focused != $0 { focused = $0 } }
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: Theme.sansUI(17),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: dynamicTypeSize.uiCategory))
        if view.font != font { view.font = font }
        if dimmedRange == nil {
            let color = UIColor(Theme.text)
            if view.textColor != color { view.textColor = color }
        }
        // The caret takes the theme caret, as on the desktop.
        view.tintColor = UIColor(Theme.caret)
        view.accessibilityLabel = placeholder
        controller.apply(
            text: text,
            selectedOffset: dimmedRange.map { NSMaxRange($0) },
            dimmedRange: dimmedRange
        )
        if focused, !view.isFirstResponder { view.becomeFirstResponder() }
        else if !focused, view.isFirstResponder { view.resignFirstResponder() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return uiView.composerSize(width: width, maxLines: maxLines)
    }
}

private extension DynamicTypeSize {
    var uiCategory: UIContentSizeCategory {
        switch self {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
}
