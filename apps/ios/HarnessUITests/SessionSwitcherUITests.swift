import XCTest

@MainActor
final class DefaultSessionSwipeUITests: XCTestCase {
    func testDefaultHeaderSwipesBothWays() {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-demo", "-sethomefilter", "", "-homeGroupBy", "none", "-phoneSplit", "off",
                               "-homeUiMode", "zen", "-homeUiPartOverrides", ""]
        app.launch()
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Streaming veil")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        let header = app.descendants(matching: .any)["session-header"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertTrue(header.label.contains("Streaming veil"))
        XCTAssertFalse(app.buttons["session-page-next"].exists)
        let controls = app.descendants(matching: .any)["session-navigation-controls"].firstMatch
        controls.swipeLeft()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "Model picker"), evaluatedWith: header)
        waitForExpectations(timeout: 5)
        controls.swipeRight()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "Streaming veil"), evaluatedWith: header)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.buttons["session-page-previous"].exists)
    }
}

@MainActor
final class SessionSwitcherUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-demo", "-sethomefilter", "", "-homeGroupBy", "none", "-phoneSplit", "off",
                               "-header-status-count", "4", "-homeUiMode", "developer", "-homeUiPartOverrides", ""]
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// The optional pager is available in the header-status fixture. Open its first session from Home.
    /// In a session the header's arrows step through sessions in one
    /// fixed order (#430: the status marks beside them are display-only, so the
    /// floating pill and its list are gone). Stepping swaps the open session in
    /// place rather than pushing another screen.
    func testHeaderArrowsJumpBetweenSessionsInPlace() {
        let card = app.buttons.containing(NSPredicate(format: "label CONTAINS %@",
                                                    "Session 1 — A long planning conversation")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()

        let header = element("session-header")
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["session-switcher"].exists)
        let position = element("session-page-position")
        XCTAssertTrue(position.label.hasPrefix("Session 1 of "), position.label)
        let before = header.label

        app.buttons["session-page-next"].tap()
        expectation(for: NSPredicate(format: "label != %@", before), evaluatedWith: header)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(position.label.hasPrefix("Session 2 of "), position.label)

        // Jumping swaps the session: one Back returns Home.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["home-group-by"].waitForExistence(timeout: 5))
    }
}
