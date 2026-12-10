import XCTest

/// Gesture driver for the frame-level regression in docs/regressions/ios-archive-transition.md.
@MainActor
final class ArchiveTransitionUITests: XCTestCase {
    func testSwipeThenTapArchive() { archive(fullSwipe: false) }
    func testFullSwipeArchive() { archive(fullSwipe: true) }

    private func archive(fullSwipe: Bool) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-header-status-count", "4", "-header-status-idle",
                               "-sethomefilter", "", "-homeGroupBy", "none", "-phoneSplit", "off"]
        app.launch()

        func row(_ number: Int) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Session \(number) —")).firstMatch
        }
        let outgoing = row(2)
        let successor = row(3)
        XCTAssertTrue(outgoing.waitForExistence(timeout: 15))
        XCTAssertTrue(outgoing.isHittable)
        XCTAssertTrue(successor.isHittable)
        let outgoingFrame = outgoing.frame
        XCTAssertGreaterThan(successor.frame.minY, outgoingFrame.minY)

        let start = outgoing.coordinate(withNormalizedOffset: CGVector(dx: fullSwipe ? 0.94 : 0.86, dy: 0.5))
        let end = outgoing.coordinate(withNormalizedOffset: CGVector(dx: fullSwipe ? 0.02 : 0.48, dy: 0.5))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: fullSwipe ? .fast : .slow, thenHoldForDuration: 0)
        if !fullSwipe {
            let archive = app.buttons["Archive"].firstMatch
            XCTAssertTrue(archive.waitForExistence(timeout: 5))
            archive.tap()
        }

        let archived = app.buttons["Collapse archived"]
        XCTAssertTrue(archived.waitForExistence(timeout: 5))
        XCTAssertEqual(successor.frame.minY, outgoingFrame.minY, accuracy: 3)
        XCTAssertTrue(outgoing.exists, "Archiving must keep the session in the Archived shelf")
        XCTAssertGreaterThan(outgoing.frame.minY, archived.frame.minY)
    }
}
