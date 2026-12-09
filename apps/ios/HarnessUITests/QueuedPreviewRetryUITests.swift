import XCTest

/// A queued image whose preview can't be read shows a failed state with Retry
/// instead of a spinner, and Retry loads it (#437). Runs on the demo queue with
/// -queued-preview-fixture, where each queued image's first read fails.
/// Needs an image in the simulator's photo library (`xcrun simctl addmedia`).
@MainActor
final class QueuedPreviewRetryUITests: XCTestCase {
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openAttachments(_ app: XCUIApplication) {
        let more = app.buttons.matching(identifier: "More queue actions")
        XCTAssertTrue(more.element(boundBy: 1).waitForExistence(timeout: 10))
        more.element(boundBy: 1).tap()
        let attachments = app.buttons["Attachments"]
        XCTAssertTrue(attachments.waitForExistence(timeout: 5))
        attachments.tap()
        XCTAssertTrue(app.staticTexts["queued-attachments-title"].waitForExistence(timeout: 5))
    }

    func testFailedPreviewOffersRetryAndRetryLoadsIt() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-phoneSplit", "off", "-route", "chat:chat-tabs", "-appshots",
                               "-queued-preview-fixture"]
        app.launch()

        // Give the second queued message an image, so it has a committed one.
        openAttachments(app)
        app.buttons["queued-attachments-add"].tap()
        app.buttons["Photos"].tap()
        let photos = app.navigationBars["Photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 10))
        let image = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        guard image.waitForExistence(timeout: 10) else {
            throw XCTSkip("Seed the simulator photo library before running")
        }
        image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        photos.buttons["Done"].tap()
        let confirm = app.buttons["queued-attachments-confirm"]
        let saveReady = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@ AND enabled == true", "Save attachments"), object: confirm)
        XCTAssertEqual(XCTWaiter.wait(for: [saveReady], timeout: 10), .completed)
        confirm.tap()
        XCTAssertTrue(app.buttons["Preview image"].waitForExistence(timeout: 10))

        // Reopen: the committed image's first read fails.
        openAttachments(app)
        let thumb = app.buttons["queued-attachment-0"]
        let failedLabel = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Retry preview of attachment 1"), object: thumb)
        XCTAssertEqual(XCTWaiter.wait(for: [failedLabel], timeout: 5), .completed,
                       "a failed read shows Retry, not a spinner")
        let footer = app.staticTexts["queued-attachments-preview-failed"]
        XCTAssertTrue(footer.exists)
        XCTAssertTrue(footer.label == "Couldn't load the preview from your computer. Tap to retry.")
        XCTAssertEqual(confirm.label, "Close", "a failed preview leaves the attachment list unchanged")
        Thread.sleep(forTimeInterval: 0.5)
        capture("queued-preview-failed")

        thumb.tap()
        let loadedLabel = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Preview attachment 1"), object: thumb)
        XCTAssertEqual(XCTWaiter.wait(for: [loadedLabel], timeout: 5), .completed, "Retry loads the preview")
        XCTAssertFalse(footer.exists)
        XCTAssertEqual(confirm.label, "Close")
        Thread.sleep(forTimeInterval: 0.5)
        capture("queued-preview-retried")
    }
}
