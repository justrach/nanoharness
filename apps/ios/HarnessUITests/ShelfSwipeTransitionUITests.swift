import XCTest

/// Gesture drivers for the swipe actions outside Home's active list (#451,
/// #452, #453): Project detail's Archive, the Asleep shelf's Archive and Wake
/// up, and the Archived shelf's Hide and Unarchive. Each asserts the settled
/// list. The transient overlap itself only shows in the frames in between;
/// docs/regressions/ios-archive-transition.md describes that frame check, and
/// these tests are what it records.
@MainActor
final class ShelfSwipeTransitionUITests: XCTestCase {
    private var app: XCUIApplication!

    /// Four idle sessions ("Session 1 —" … "Session 4 —"), nothing asleep and
    /// nothing hidden from the archived shelf, whatever an earlier run saved.
    private func launch(_ extra: [String] = [], asleep: [String] = []) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        let sleeping = asleep.map { "<key>\($0)</key><real>4102444800</real>" }.joined()
        app.launchArguments = ["-demo", "-header-status-count", "4", "-header-status-idle",
                               "-sethomefilter", "", "-homeGroupBy", "none", "-phoneSplit", "off",
                               "-archivedHidden.v1", "<array/>",
                               "-activity.sleepingSessions", "<dict>\(sleeping)</dict>"] + extra
        app.launch()
    }

    private func row(_ number: Int) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Session \(number) —")).firstMatch
    }

    private func rows(_ number: Int) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Session \(number) —"))
    }

    private enum Edge { case leading, trailing }

    /// Reveal a row's swipe actions and tap one, the way a person does.
    private func swipe(_ element: XCUIElement, _ edge: Edge, tap action: String) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        let from = edge == .trailing ? 0.86 : 0.14
        let to = edge == .trailing ? 0.48 : 0.52
        element.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
            .press(forDuration: 0.08,
                   thenDragTo: element.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 0)
        let button = app.buttons[action].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "\(action) should be revealed")
        button.tap()
    }

    private func settle() { Thread.sleep(forTimeInterval: 1.0) }

    // MARK: #451 Project detail

    func testProjectDetailArchive() {
        launch(["-route", "space:space-harness"])
        let outgoing = row(2), successor = row(3)
        XCTAssertTrue(outgoing.waitForExistence(timeout: 15))
        let slot = outgoing.frame
        swipe(outgoing, .trailing, tap: "Archive")
        XCTAssertTrue(app.buttons["Collapse archived"].waitForExistence(timeout: 5))
        settle()
        XCTAssertEqual(successor.frame.minY, slot.minY, accuracy: 3, "the next session takes the slot")
        XCTAssertEqual(rows(2).count, 1, "one copy of the archived session")
        XCTAssertGreaterThan(row(2).frame.minY, app.buttons["Collapse archived"].frame.minY,
                             "the archived session is in the shelf")
    }

    // MARK: #452 Asleep shelf

    func testAsleepShelfArchive() {
        launch(asleep: ["header-status-1", "header-status-2", "header-status-3"])
        let outgoing = app.buttons["asleep-row-header-status-1"]
        XCTAssertTrue(outgoing.waitForExistence(timeout: 15))
        let slot = outgoing.frame
        let successorId = sleepingRow(below: slot)
        swipe(outgoing, .trailing, tap: "Archive")
        XCTAssertTrue(app.buttons["Collapse archived"].waitForExistence(timeout: 5))
        settle()
        XCTAssertFalse(outgoing.exists, "the archived session left the Asleep shelf")
        XCTAssertEqual(app.buttons[successorId].frame.minY, slot.minY, accuracy: 3,
                       "the next sleeping session takes the slot")
        XCTAssertEqual(rows(2).count, 1, "one copy of the archived session")
        XCTAssertGreaterThan(row(2).frame.minY, app.buttons["Collapse archived"].frame.minY)
    }

    func testAsleepShelfWake() {
        launch(asleep: ["header-status-1", "header-status-2", "header-status-3"])
        let outgoing = app.buttons["asleep-row-header-status-1"]
        XCTAssertTrue(outgoing.waitForExistence(timeout: 15))
        let shelf = app.buttons["asleep-shelf-header"]
        swipe(outgoing, .leading, tap: "Wake up")
        settle()
        XCTAssertFalse(outgoing.exists, "the woken session left the Asleep shelf")
        XCTAssertEqual(rows(2).count, 1, "one copy of the woken session")
        XCTAssertLessThanOrEqual(row(2).frame.maxY, shelf.frame.minY + 1, "the woken session is in the active list")
    }

    private func sleepingRow(below slot: CGRect) -> String {
        let candidates = ["header-status-2", "header-status-3"].map { "asleep-row-\($0)" }
        let next = candidates.min { app.buttons[$0].frame.minY < app.buttons[$1].frame.minY }!
        XCTAssertGreaterThan(app.buttons[next].frame.minY, slot.minY)
        return next
    }

    // MARK: #453 Archived shelf

    /// Archive Sessions 2, 3 and 4 from Home through each row's context menu,
    /// which keeps the setup off the swipe path under test.
    private func archiveThree() {
        for number in 2...4 {
            let target = row(number)
            XCTAssertTrue(target.waitForExistence(timeout: 15))
            target.press(forDuration: 1.0)
            let archive = app.buttons["Archive"].firstMatch
            XCTAssertTrue(archive.waitForExistence(timeout: 5))
            archive.tap()
            settle()
        }
        XCTAssertTrue(app.buttons["Collapse archived"].waitForExistence(timeout: 5))
    }

    /// The archived rows, top to bottom.
    private func archivedOrder() -> [Int] {
        let header = app.buttons["Collapse archived"].frame.minY
        return (2...4).filter { row($0).frame.minY > header }.sorted { row($0).frame.minY < row($1).frame.minY }
    }

    func testArchivedShelfHide() {
        launch()
        archiveThree()
        let order = archivedOrder()
        XCTAssertEqual(order.count, 3)
        let outgoing = row(order[0]), successor = row(order[1])
        let slot = outgoing.frame
        swipe(outgoing, .leading, tap: "Hide")
        settle()
        XCTAssertFalse(row(order[0]).exists, "a hidden session leaves the shelf")
        XCTAssertEqual(successor.frame.minY, slot.minY, accuracy: 3, "the next archived session takes the slot")
    }

    func testArchivedShelfUnarchive() {
        launch()
        archiveThree()
        let order = archivedOrder()
        XCTAssertEqual(order.count, 3)
        let outgoing = row(order[0])
        swipe(outgoing, .trailing, tap: "Unarchive")
        settle()
        XCTAssertEqual(rows(order[0]).count, 1, "one copy of the unarchived session")
        XCTAssertLessThanOrEqual(row(order[0]).frame.maxY, app.buttons["Collapse archived"].frame.minY + 1,
                                 "the unarchived session is back in the active list")
    }
}
