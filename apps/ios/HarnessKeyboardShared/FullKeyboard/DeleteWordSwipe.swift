// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import CoreGraphics
import Foundation
import UIKit

@MainActor
protocol KeyboardTextEditingTarget: AnyObject {
    var documentContextBeforeInput: String? { get }
    var documentContextAfterInput: String? { get }
    var selectedText: String? { get }
    var hasText: Bool { get }
    var autocapitalizationType: UITextAutocapitalizationType? { get }
    var smartQuotesType: UITextSmartQuotesType? { get }
    var smartDashesType: UITextSmartDashesType? { get }
    func insertText(_ text: String)
    func deleteBackward()
    func adjustTextPosition(byCharacterOffset offset: Int)
}

@MainActor
extension KeyboardTextEditingTarget {
    var hasText: Bool {
        documentContextBeforeInput?.isEmpty == false
            || documentContextAfterInput?.isEmpty == false
            || selectedText?.isEmpty == false
    }
    var autocapitalizationType: UITextAutocapitalizationType? { nil }
    var smartQuotesType: UITextSmartQuotesType? { nil }
    var smartDashesType: UITextSmartDashesType? { nil }
}

@MainActor
final class DocumentProxyTextTarget: KeyboardTextEditingTarget {
    private weak var proxy: (any UITextDocumentProxy)?

    init(proxy: any UITextDocumentProxy) {
        self.proxy = proxy
    }

    var documentContextBeforeInput: String? { proxy?.documentContextBeforeInput }
    var documentContextAfterInput: String? { proxy?.documentContextAfterInput }
    var selectedText: String? { proxy?.selectedText }
    var hasText: Bool { proxy?.hasText ?? false }
    var autocapitalizationType: UITextAutocapitalizationType? { proxy?.autocapitalizationType }
    var smartQuotesType: UITextSmartQuotesType? { proxy?.smartQuotesType }
    var smartDashesType: UITextSmartDashesType? { proxy?.smartDashesType }
    func insertText(_ text: String) { proxy?.insertText(text) }
    func deleteBackward() { proxy?.deleteBackward() }
    func adjustTextPosition(byCharacterOffset offset: Int) { proxy?.adjustTextPosition(byCharacterOffset: offset) }
}

/// Slide left from Backspace to delete word-by-word; slide right before lifting to restore
/// deleted words in place.
@MainActor
final class DeleteWordSwipe {
    let touchID: Int
    private let startX: CGFloat
    private let stepWidth: CGFloat
    private unowned let target: any KeyboardTextEditingTarget
    private var deleted: [String] = []
    private(set) var isActive = false
    var onStepHaptic: (() -> Void)?

    init(target: any KeyboardTextEditingTarget, touchID: Int, startX: CGFloat, keyWidth: CGFloat) {
        self.target = target
        self.touchID = touchID
        self.startX = startX
        self.stepWidth = max(18, keyWidth)
    }

    var deletedWordCount: Int { deleted.count }

    @discardableResult
    func move(to x: CGFloat) -> Bool {
        let wanted = max(0, Int(((startX - x) / stepWidth).rounded(.down)))
        if !isActive {
            guard wanted > 0 else { return false }
            isActive = true
        }
        var changed = false
        while deleted.count < wanted, deleteOneWord() {
            changed = true
        }
        while deleted.count > wanted, let word = deleted.popLast() {
            target.insertText(word)
            onStepHaptic?()
            changed = true
        }
        return isActive || changed
    }

    func finish() {
        deleted.removeAll()
    }

    private func deleteOneWord() -> Bool {
        guard let before = target.documentContextBeforeInput,
              let count = Self.wordLength(before: before) else {
            return false
        }
        let chunk = String(before.suffix(count))
        for _ in 0..<count {
            target.deleteBackward()
        }
        deleted.append(chunk)
        onStepHaptic?()
        return true
    }

    /// Counts characters at the end of `before` belonging to the last word plus any trailing
    /// spaces/punctuation after it (matching Option-Delete on macOS).
    static func wordLength(before: String) -> Int? {
        guard !before.isEmpty else { return nil }
        var count = 0
        var index = before.endIndex
        while index > before.startIndex, !isWordCharacter(before[before.index(before: index)]) {
            index = before.index(before: index)
            count += 1
        }
        while index > before.startIndex, isWordCharacter(before[before.index(before: index)]) {
            index = before.index(before: index)
            count += 1
        }
        return count > 0 ? count : nil
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        if character.isLetter || character.isNumber || character == "_" { return true }
        return character == "'" || character == "’"
    }
}
