import XCTest

@MainActor
final class DesktopPolishUITests: XCTestCase {
    private func launch(_ extra: [String]) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-sethomefilter", "", "-phoneSplit", "off"] + extra
        app.launch()
        return app
    }

    private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testEverySetupStepKeepsItsPrimaryActionInReach() {
        let steps = ["agent", "effort", "autonomy", "notify", "keyboard", "ready"]
        for (index, step) in steps.enumerated() {
            let app = launch(["-setup-flow", "-setup-step", String(index)])
            let page = app.descendants(matching: .any)["setup-\(step)"].firstMatch
            XCTAssertTrue(page.waitForExistence(timeout: 10), step)
            let next = app.buttons["setup-next"].firstMatch
            XCTAssertTrue(next.waitForExistence(timeout: 5), step)
            keep(app, "setup-\(step)")
            XCTAssertTrue(next.isHittable, step)
            XCTAssertTrue(app.frame.contains(next.frame), step)
            app.terminate()
        }
    }

    func testWelcomeDistinguishesComputerSetupFromFirstChat() {
        let setup = launch(["-onboarding-nocomputer"])
        XCTAssertTrue(setup.staticTexts["Bring in your agent"].waitForExistence(timeout: 10))
        XCTAssertTrue(setup.buttons["onboarding-copy-link"].exists)
        XCTAssertTrue(setup.buttons["onboarding-share-link"].exists)
        keep(setup, "welcome-connect")
        setup.terminate()

        let ready = launch(["-onboarding-ready"])
        let empty = ready.staticTexts["home-empty"]
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        XCTAssertTrue(empty.label.contains("No sessions yet"), empty.label)
        XCTAssertFalse(ready.staticTexts["Bring in your agent"].exists)
        keep(ready, "welcome-ready")
    }

    func testRecoveryCardsKeepProviderGuidance() {
        let app = launch(["-route", "chat:chat-tabs", "-errors"])
        let labels = app.descendants(matching: .any).matching(identifier: "error-chip-label")
        XCTAssertTrue(labels.firstMatch.waitForExistence(timeout: 15))
        let headings = labels.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(headings.contains("Signed out"), "\(headings)")
        XCTAssertTrue(headings.contains("Limit reached"), "\(headings)")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "error-chip-hint").count, 2)
        keep(app, "recovery")
    }
}
