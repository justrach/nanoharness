// The composer's Steer and the closed Attachments editor's lease, on screen
// (docs/test-plans/ios-composer-steer.md, CS-UI and LR-UI rows). Demo data only.
//
// `-demo-queue-steering` runs a turn on a host that can steer (DemoDataset).
// `-demo-queue-release-fails` makes the demo Attachments editor hold a lease
// that the host keeps (the row shows its `.editing` gate for this phone):
// every release on close goes unconfirmed, and Retry release confirms it.

import XCTest

@MainActor
final class ComposerSteerUITests: XCTestCase {
    private let unconfirmed = "The chat host didn’t confirm it let the queued message go. Retry, or it will need review before it sends."

    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        // Pin the phone split off: PhoneSplitUITests' "Try it" saves a split mode in the app's defaults.
        app.launchArguments = ["-demo", "-phoneSplit", "off", "-route", "chat:chat-tabs", "-appshots"] + extra
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        return app
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// CS-UI-1: with text during a turn on a host that can steer, the send
    /// button says Steer when the chip does, and Queue when the chip does.
    func testTheSendButtonSaysSteerOnlyWhenItSteers() {
        let app = launch(["-demo-queue-steering"])
        let input = app.textViews["composer-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Use the shorter example")
        let chip = app.buttons["composer-steer-mode"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        if !chip.label.contains("Steer") { chip.tap() }
        XCTAssertTrue(chip.label.contains("Steer"), "the demo host and agent can steer: \(chip.label)")
        let send = app.buttons["composer-send"]
        XCTAssertEqual(send.label, "Steer message", "Steer was announced as Queue message (#432)")
        capture("composer-steer")

        chip.tap()
        XCTAssertTrue(chip.label.contains("Queue"), chip.label)
        XCTAssertEqual(send.label, "Queue message")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "will wait for the turn to end"))
            .firstMatch.exists, "choosing Queue needs no explanation")
        capture("composer-queue")
    }

    private func openAttachments(_ app: XCUIApplication, row: Int) -> XCUIElement {
        let more = app.buttons.matching(identifier: "More queue actions")
        XCTAssertTrue(more.element(boundBy: row).waitForExistence(timeout: 10))
        more.element(boundBy: row).tap()
        let attachments = app.buttons["Attachments"]
        XCTAssertTrue(attachments.waitForExistence(timeout: 5))
        XCTAssertTrue(attachments.isEnabled, "the row's Attachments must open")
        attachments.tap()
        let confirm = app.buttons["queued-attachments-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        return confirm
    }

    /// LR-UI-1 … LR-UI-3: an unconfirmed release is shown on the row and in a
    /// notice with Retry release; the editor reopens on the held lease; a
    /// confirmed retry frees the row.
    func testAnUnconfirmedReleaseIsShownCanBeReopenedAndRetried() {
        let app = launch(["-demo-queue-release-fails"])
        var close = openAttachments(app, row: 1)
        XCTAssertEqual(close.label, "Close")
        close.tap()

        // LR-UI-1
        let notice = app.staticTexts[unconfirmed]
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "closing must say the host kept the row (#438)")
        XCTAssertTrue(app.staticTexts["Release not confirmed"].exists, "the row shows what the host holds")
        let retry = app.buttons["Retry release"]
        XCTAssertTrue(retry.exists)
        capture("queue-release-unconfirmed")

        // LR-UI-2: reopen on the lease this phone still holds.
        close = openAttachments(app, row: 1)
        XCTAssertFalse(app.staticTexts["That queued message is being edited on another device."].exists)
        capture("queue-release-reopened")
        close.tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "closing again is still unconfirmed")

        // LR-UI-3
        retry.tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Release not confirmed"].exists)
        XCTAssertFalse(app.buttons["Retry release"].exists)
        XCTAssertTrue(app.staticTexts["Then review keyboard navigation."].exists, "the freed row shows its text")
        capture("queue-release-retried")
    }
}
