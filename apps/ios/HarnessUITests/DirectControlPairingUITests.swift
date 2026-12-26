import XCTest

@MainActor
final class DirectControlPairingUITests: XCTestCase {
    func testPairingLinkOpensHostReviewAndWaitsForSend() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demo-direct-control-pairing", "-phoneSplit", "off"]
        app.open(try XCTUnwrap(URL(string: "harness://pair?host=fixture&invite=fixture-invitation")))
        let send = app.buttons["direct-pair-send-offer"]
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Field Notes Linux"].exists)
        XCTAssertFalse(app.staticTexts["direct-pair-code"].exists)
        capture("pairing-link-review")
        send.tap()
        let code = app.staticTexts["direct-pair-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertEqual(code.label, "2673-1f9c-b310")
        XCTAssertFalse(app.buttons["Confirm"].exists)
        capture("pairing-link-comparison")
    }

    func testPairingOffersPasteAlongsideManualHostSelection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demo-direct-control-pairing", "-phoneSplit", "off"]
        app.launch()
        let settings = app.buttons["home-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let pairing = app.descendants(matching: .any)["settings-pair-device"].firstMatch
        for _ in 0..<5 where !pairing.isHittable { app.swipeUp() }
        XCTAssertTrue(pairing.isHittable)
        pairing.tap()
        let host = app.descendants(matching: .any)["direct-pair-host-fixture"].firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        capture("pairing-host-list")
        XCTAssertTrue(app.descendants(matching: .any)["direct-pair-paste"].firstMatch.exists)
        XCTAssertFalse(app.buttons["direct-pair-send-offer"].exists)
    }

    func testPairingOnANonMacShowsAComparisonCodeButNoConfirmationControl() {
        continueAfterFailure = false
        for appearance in ["light", "dark"] {
            let app = XCUIApplication()
            XCUIDevice.shared.orientation = .portrait
            app.launchArguments = ["-demo", "-demo-direct-control-pairing", "-phoneSplit", "off",
                                   "-theme.mode", appearance, "-theme.\(appearance)", "codegraff-\(appearance)",
                                   "-theme.followDesktop", "NO"]
            app.launch()
            let settings = app.buttons["home-settings"].firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 8))
            settings.tap()
            let pairing = app.descendants(matching: .any)["settings-pair-device"].firstMatch
            for _ in 0..<5 where !pairing.isHittable { app.swipeUp() }
            XCTAssertTrue(pairing.isHittable)
            pairing.tap()

            let host = app.descendants(matching: .any)["direct-pair-host-fixture"].firstMatch
            XCTAssertTrue(host.waitForExistence(timeout: 5))
            host.tap()
            let send = app.buttons["direct-pair-send-offer"]
            XCTAssertTrue(send.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["direct-pair-code"].exists)
            capture("direct-control-invitation-\(appearance)")
            send.tap()

            let code = app.staticTexts["direct-pair-code"]
            XCTAssertTrue(code.waitForExistence(timeout: 5))
            XCTAssertEqual(code.label, "2673-1f9c-b310")
            let confirmation = app.staticTexts["direct-pair-host-confirmation"]
            XCTAssertTrue(confirmation.label.contains("Confirm on Field Notes Linux"))
            XCTAssertFalse(app.buttons["Confirm"].exists)
            XCTAssertFalse(app.staticTexts["Paired"].exists)
            capture("direct-control-comparison-\(appearance)")
            app.terminate()
        }
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
