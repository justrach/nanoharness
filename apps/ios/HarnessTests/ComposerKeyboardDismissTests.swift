import XCTest
@testable import Harness

/// The inline prompt lets a swipe down drag the keyboard away, as the Write
/// sheet does (#446). ComposerKeyboardUITests drives the gesture itself.
@MainActor
final class ComposerKeyboardDismissTests: XCTestCase {
    func testInlinePromptDismissesTheKeyboardInteractively() {
        let view = ComposerEditor.makeTextView(controller: ComposerEditorController())
        XCTAssertEqual(view.keyboardDismissMode, .interactive)
        XCTAssertTrue(view.alwaysBounceVertical, "a short draft still carries the drag")
        XCTAssertEqual(view.accessibilityIdentifier, "composer-input")
    }
}
