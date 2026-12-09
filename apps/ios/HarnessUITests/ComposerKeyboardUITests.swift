import XCTest

/// The inline prompt box and the keyboard (#446).
@MainActor
final class ComposerKeyboardUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    private func launch() {
        app.launchArguments = ["-demo", "-phoneSplit", "off", "-route", "chat:chat-tabs"]
        app.launch()
    }

    private var composer: XCUIElement { app.descendants(matching: .any)["composer-input"].firstMatch }
    private var keyboard: XCUIElement { app.keyboards.firstMatch }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func wait(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func showKeyboard() {
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "tapping the prompt shows the keyboard")
    }

    /// Drag down from inside the prompt box into the keyboard.
    private func swipeDownInsideComposer() {
        let start = composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0)
    }

    /// #446: a swipe down that starts in the prompt box puts the keyboard away
    /// and leaves the draft as it was, for an empty draft and a short one.
    func testSwipeDownInPromptDismissesKeyboard() {
        launch()
        showKeyboard()
        swipeDownInsideComposer()
        XCTAssertTrue(wait(keyboard, "exists == false"), "an empty prompt: the swipe dismisses the keyboard")

        showKeyboard()
        composer.typeText("Short draft")
        capture("prompt-keyboard-shown")
        swipeDownInsideComposer()
        XCTAssertTrue(wait(keyboard, "exists == false"), "a short draft: the swipe dismisses the keyboard")
        capture("prompt-keyboard-dismissed")
        XCTAssertEqual(composer.value as? String, "Short draft", "the draft is unchanged")
    }
}
