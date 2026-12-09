import XCTest

/// #379: a chat whose host has Allow remote control off says so above the
/// composer and does not send, while what was typed, the transcript and
/// navigation stay. Rows RC-UI-* in docs/test-plans/ios-remote-control-off.md.
///
/// The demo host ("dev-mac") answers `GetRemoteControl` from launch flags the
/// implementer adds: `-demo-remote-control-off` (always off, this phone not
/// allowed) and `-demo-remote-control-off-once` (off, then on for every later
/// check). Not run by CI; run locally (see the plan's Commands).
@MainActor
final class RemoteControlGateUITests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ flags: [String], extra: [String] = []) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["-demo", "-sethomefilter", "", "-phoneSplit", "off",
                               "-route", "chat:chat-tabs"] + flags + extra
        app.launch()
        XCTAssertTrue(app.otherElements["transcript"].waitForExistence(timeout: 15))
    }

    private var notice: XCUIElement { app.descendants(matching: .any)["remote-control-off-notice"].firstMatch }
    private var checkAgain: XCUIElement { app.buttons["remote-control-check-again"] }
    private var composer: XCUIElement { app.descendants(matching: .any)["composer-input"].firstMatch }
    private var send: XCUIElement { app.buttons["composer-send"] }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func bubbles(_ text: String) -> XCUIElementQuery {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text))
    }

    /// RC-UI-1 (RC-1, RC-3, RC-4, RC-E9): the notice explains, Send is
    /// disabled, a typed draft stays in the box, nothing is sent, and the
    /// person can still leave the chat.
    func testTheGateExplainsKeepsTheDraftAndSendsNothing() {
        launch(["-demo-remote-control-off"])
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "the composer must say remote control is off")
        XCTAssertTrue(notice.label.hasPrefix("Remote control is off. To send a prompt, open Settings → Devices on "),
                      notice.label)
        XCTAssertTrue(notice.label.hasSuffix(" and turn on Allow remote control."), notice.label)
        XCTAssertTrue(checkAgain.exists)
        XCTAssertEqual(checkAgain.label, "Check again")
        // RC-B12: a 44 pt hit area, as DESIGN.md asks of a 36 pt capsule.
        XCTAssertGreaterThanOrEqual(checkAgain.frame.height, 44, "\(checkAgain.frame)")
        capture("remote-control-off")

        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText("synthetic blocked prompt")
        XCTAssertEqual(composer.value as? String, "synthetic blocked prompt", "drafts stay available")
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled, "submission is disabled while remote control is off")
        send.tap()
        XCTAssertEqual(bubbles("synthetic blocked prompt").count, 0, "no sent bubble")
        XCTAssertEqual(composer.value as? String, "synthetic blocked prompt", "the draft is not cleared")

        // Navigation stays: back to the list and into the chat again, the draft still there.
        app.swipeDown()
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Tool group header colors")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.value as? String, "synthetic blocked prompt")
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
    }

    /// RC-UI-2 (RC-7, RC-E2): Check again finds it on; the notice goes and
    /// Send works, with the draft intact.
    func testCheckAgainReopensSendingAndKeepsTheDraft() {
        launch(["-demo-remote-control-off-once"])
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        composer.tap()
        composer.typeText("synthetic kept draft")
        app.swipeDown()
        checkAgain.tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: notice)
        wait(for: [gone], timeout: 10)
        XCTAssertEqual(composer.value as? String, "synthetic kept draft")
        XCTAssertTrue(send.isEnabled)
        capture("remote-control-back-on")
    }

    /// RC-UI-3 (RC-E10): at the largest accessibility text size the notice and
    /// its button stay on screen and reachable.
    func testTheGateFitsAtTheLargestTextSize() {
        launch(["-demo-remote-control-off"],
               extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(notice.frame), "the notice must not run off screen")
        XCTAssertTrue(checkAgain.isHittable, "Check again must stay reachable")
        XCTAssertTrue(window.contains(checkAgain.frame))
        capture("remote-control-off-xxxl")
    }
}
