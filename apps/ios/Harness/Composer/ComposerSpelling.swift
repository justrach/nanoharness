import UIKit

/// Tracks only the final word of a focused draft. A native correction
/// and a deliberate choice in QuickType have the same delegate events.
@MainActor @Observable
final class ComposerSpelling {
    struct Word: Equatable {
        let text: String
        let range: NSRange
    }

    struct Offer: Equatable {
        let current: Word
        let replacement: String
    }

    private(set) var offer: Offer?
    private var substitution: (original: String, current: Word)?
    private var lookup: Task<Void, Never>?
    @ObservationIgnored private lazy var checker = UITextChecker()

    func clear() {
        lookup?.cancel()
        lookup = nil
        offer = nil
        substitution = nil
    }

    static func lastWord(in view: UITextView) -> Word? {
        guard view.isFirstResponder, view.markedTextRange == nil,
              view.autocorrectionType != .no, view.spellCheckingType != .no,
              view.selectedRange == NSRange(location: view.textStorage.length, length: 0),
              view.textInputMode?.primaryLanguage?.hasPrefix("en") == true else { return nil }
        let source = view.textStorage.string
        // Keep a single trailing space out of the replacement. Only prose
        // words qualify. Leave commands, paths, handles and code alone.
        let end = source.last == " " ? source.index(before: source.endIndex) : source.endIndex
        let tail = source[..<end].suffix(25)
        let start = tail.lastIndex(where: \.isWhitespace).map { tail.index(after: $0) } ?? tail.startIndex
        let token = tail[start...]
        guard (4...24).contains(token.utf8.count), token.allSatisfy(\.isLetter),
              !source.hasPrefix("/"), !source.contains("`") else { return nil }
        return Word(text: String(token), range: NSRange(start..<end, in: source))
    }

    func willChange(_ view: UITextView, range: NSRange, replacement: String) {
        if replacement == " ", range.length == 0, range.location == view.textStorage.length { return }
        substitution = nil
        guard range.length > 0, replacement.allSatisfy(\.isLetter),
              let original = Self.lastWord(in: view), original.range == range else { return }
        let current = Word(text: replacement, range: NSRange(location: range.location, length: replacement.utf16.count))
        substitution = (original.text, current)
    }

    func changed(_ view: UITextView) {
        lookup?.cancel()
        guard let current = Self.lastWord(in: view) else { clear(); return }
        if substitution?.current != current { substitution = nil }
        if offer?.current == current { return }
        offer = nil
        let input = substitution?.original ?? current.text
        // Avoid querying the dictionary for every intermediate prefix.
        lookup = Task { [weak self, weak view] in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard let self, let view, Self.lastWord(in: view) == current else { return }
            let locale = view.textInputMode?.primaryLanguage?.replacingOccurrences(of: "-", with: "_") ?? ""
            let language = UITextChecker.availableLanguages.contains(locale) ? locale : "en_US"
            guard let answer = ComposerSpellingRule.recommend(input, checker: checker, language: language),
                  answer.caseInsensitiveCompare(current.text) != .orderedSame else { return }
            offer = Offer(current: current, replacement: answer)
        }
    }

    func accept(_ choice: Offer, in view: UITextView) {
        guard choice == offer, Self.lastWord(in: view) == choice.current else { clear(); return }
        let range = choice.current.range
        guard let start = view.position(from: view.beginningOfDocument, offset: range.location),
              let end = view.position(from: start, offset: range.length),
              let span = view.textRange(from: start, to: end) else { return }
        clear()
        view.replace(span, withText: choice.replacement)
        view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
    }
}
