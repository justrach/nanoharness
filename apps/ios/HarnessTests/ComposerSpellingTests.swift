import UIKit
import XCTest
@testable import Harness

private final class SpellCheckerStub: UITextChecker {
    var words = ["help", "hello", "hello"]
    override func rangeOfMisspelledWord(in string: String, range: NSRange, startingAt offset: Int,
                                        wrap: Bool, language: String) -> NSRange {
        XCTAssertEqual(language, "en_GB")
        if string == "help" || string == "hello" { return NSRange(location: NSNotFound, length: 0) }
        if string == "partial" { return NSRange(location: 2, length: 5) }
        return range
    }

    override func guesses(forWordRange range: NSRange, in string: String, language: String) -> [String]? {
        XCTAssertEqual(language, "en_GB")
        return words
    }
}

private final class SpellTestMode: UITextInputMode {
    var language: String? = "en-US"
    override var primaryLanguage: String? { language }
}

private final class SpellTestView: UITextView {
    let mode = SpellTestMode()
    var isTestFocused = true
    var composing = false
    override var isFirstResponder: Bool { isTestFocused }
    override var textInputMode: UITextInputMode? { mode }
    override var markedTextRange: UITextRange? {
        composing ? textRange(from: beginningOfDocument, to: endOfDocument) : nil
    }

    func setDraft(_ draft: String) {
        text = draft
        selectedRange = NSRange(location: draft.utf16.count, length: 0)
    }
}

@MainActor
final class ComposerSpellingTests: XCTestCase {
    func testDictionaryFiltersAndCapitalization() {
        let checker = SpellCheckerStub()
        func answer(_ word: String) -> String? {
            ComposerSpellingRule.recommend(word, checker: checker, language: "en_GB")
        }
        for word in ["hey", "hElo", "HELO", "hélo", "1elo", String(repeating: "a", count: 25),
                     "Hello", "help", "partial"] {
            XCTAssertNil(answer(word), word)
        }
        XCTAssertEqual(answer("Helo"), "Hello")
        XCTAssertEqual(answer("helo"), "hello")
        checker.words = ["", "helo", "he1o", "HELP", "nonsense"]
        XCTAssertNil(answer("helo"))
    }

    func testUniqueRepairsAndTies() {
        let rank = ComposerSpellingRule.ranked
        XCTAssertEqual(rank("helo", ["help", "hello"]), "hello")
        XCTAssertEqual(rank("helllo", ["help", "hello"]), "hello")
        XCTAssertEqual(rank("helo", ["help", "hello", "heelo"]), "help")
        XCTAssertEqual(rank("helo", ["help", "hellx"]), "help")
        XCTAssertEqual(rank("hlelo", ["help", "hello"]), "hello")
        XCTAssertEqual(rank("hlelo", ["help", "hellx"]), "help")
        XCTAssertEqual(rank("hlelo", ["help", "hello", "hlleo"]), "help")
        XCTAssertEqual(rank("adres", ["address", "dares"]), "address")
    }

    func testFinalWordRequiresFocusedEnglishProse() {
        let view = SpellTestView()
        func token() -> String? { ComposerSpelling.lastWord(in: view)?.text }
        for draft in ["/run Helo", "try \u{60}code\u{60} Helo", "foo/Helo", "@Helo", "Helo  ", "Hey",
                      "Helo\n", "Helo2", String(repeating: "x", count: 25)] {
            view.setDraft(draft)
            XCTAssertNil(token(), draft)
        }
        view.setDraft("👋 Helo ")
        XCTAssertEqual(token(), "Helo")
        XCTAssertEqual(ComposerSpelling.lastWord(in: view)?.range, NSRange(location: 3, length: 4))
        view.isTestFocused = false
        XCTAssertNil(token())
        view.isTestFocused = true
        view.composing = true
        XCTAssertNil(token())
        view.composing = false
        view.mode.language = "fr-FR"
        XCTAssertNil(token())
        view.mode.language = nil
        XCTAssertNil(token())
        view.mode.language = "en-GB"
        XCTAssertEqual(token(), "Helo")
        view.spellCheckingType = .no
        XCTAssertNil(token())
        view.spellCheckingType = .yes
        view.autocorrectionType = .no
        XCTAssertNil(token())
        view.autocorrectionType = .yes
        view.selectedRange = NSRange(location: 3, length: 0)
        XCTAssertNil(token())
        view.selectedRange = NSRange(location: 3, length: 5)
        XCTAssertNil(token())
    }

    func testTapRevalidatesOfferAndCaret() async throws {
        for attempt in 0..<3 {
            let view = SpellTestView()
            let model = ComposerSpelling()
            view.setDraft("👋 Helo")
            model.willChange(view, range: NSRange(location: 3, length: 4), replacement: "Help")
            view.setDraft("👋 Help")
            model.willChange(view, range: view.selectedRange, replacement: " ")
            view.setDraft("👋 Help ")
            let ready = expectation(description: "Spelling offer")
            model.changed(view)
            withObservationTracking { _ = model.offer } onChange: { ready.fulfill() }
            await fulfillment(of: [ready], timeout: 2)
            let choice = try XCTUnwrap(model.offer)
            XCTAssertEqual(choice.replacement, "Hello")
            if attempt == 0 {
                view.selectedRange = NSRange(location: 3, length: 0)
                model.accept(choice, in: view)
            } else if attempt == 1 {
                model.accept(.init(current: choice.current, replacement: "Other"), in: view)
            } else {
                model.accept(choice, in: view)
            }
            XCTAssertNil(model.offer)
            XCTAssertEqual(view.text, attempt == 2 ? "👋 Hello " : "👋 Help ")
            if attempt == 2 { XCTAssertEqual(view.selectedRange, NSRange(location: 9, length: 0)) }
        }
    }
}
