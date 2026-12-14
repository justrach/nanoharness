import XCTest

@MainActor
final class TerminalTabsUITests: XCTestCase {
    private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The demo shell handles exit locally. Run with the simulator software keyboard on.
    func testExitedTabKeepsOutputAndReleasesKeyboard() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-phoneSplit", "off", "-homeUiMode", "developer",
                               "-homeUiPartOverrides", "", "-route", "chat:chat-tabs"]
        app.launch()
        let open = app.buttons["chip-new-terminal"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()

        let add = app.buttons["new-terminal-tab-button"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        for _ in 0..<4 { add.tap() }
        let fifth = app.buttons["terminal-tab-5"]
        XCTAssertTrue(fifth.waitForExistence(timeout: 5))
        XCTAssertTrue(fifth.isSelected && fifth.isHittable)
        let close = app.buttons["close-terminal-tab-5"]
        XCTAssertTrue(close.isHittable)
        for button in [fifth, close, add] {
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        keep(app, "terminal-tabs")

        let focus = app.buttons["Focus keyboard"]
        focus.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        // On a fresh simulator the QuickPath lesson covers the keys.
        let lesson = app.otherElements["UIContinuousPathIntroductionView"].firstMatch
        if lesson.waitForExistence(timeout: 1) {
            lesson.buttons["Continue"].tap()
            XCTAssertTrue(lesson.waitForNonExistence(timeout: 5))
        }
        // The terminal's UIKeyInput is a hidden responder, not a text field.
        // Send each key through the software keyboard the user sees.
        for letter in ["e", "x", "i", "t"] {
            keyboard.keys[letter].tap()
        }
        keyboard.buttons["Return"].tap()
        let exited = app.staticTexts["Exited 0"]
        XCTAssertTrue(exited.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertFalse(focus.exists)
        XCTAssertFalse(app.buttons["term-key-ctrl"].exists)
        XCTAssertTrue(app.buttons["Copy terminal output"].isHittable)
        app.descendants(matching: .any)["host-terminal-surface"].firstMatch.tap()
        XCTAssertFalse(keyboard.waitForExistence(timeout: 1))
        keep(app, "terminal-exited")

        app.buttons["terminal-tab-4"].tap()
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["term-key-ctrl"].exists)
        fifth.tap()
        XCTAssertTrue(exited.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(fifth.waitForNonExistence(timeout: 5))
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["terminal-tab-1"].isHittable)
    }
}
