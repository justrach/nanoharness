import XCTest

@MainActor
final class ConnectionUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }

    func testOpenChatShowsOfflineHostWhilePhoneIsConnected() {
        // The demo cloud host is offline; the demo phone stays connected.
        app.launchArguments = ["-demo", "-phoneSplit", "off", "-route", "chat:chat-deploy"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Wrangler deploy hygiene"].waitForExistence(timeout: 10))
        let offline = app.staticTexts["Codegraff Cloud is offline"]
        let appeared = offline.waitForExistence(timeout: 5)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "chat-host-offline"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(appeared, "An open chat should name its offline host, not leave the status strip empty")
    }

    /// Settings > Diagnostics > Connection answers "why offline?" in plain words, with a Copy button.
    func testConnectionScreenShowsSignInRegistryAndDevices() {
        app.launchArguments = ["-demo", "-sethomefilter", ""]
        app.launch()
        let settings = app.buttons["home-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let link = app.buttons["settings-connection"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()

        XCTAssertTrue(app.navigationBars["Connection"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Account"].exists)
        XCTAssertTrue(app.staticTexts["Access token"].exists)
        XCTAssertTrue(app.staticTexts["Last refresh"].exists)
        XCTAssertTrue(app.staticTexts["Status"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        app.swipeUp()
        XCTAssertTrue(app.buttons["Copy report"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Refresh"].exists)
    }
}
