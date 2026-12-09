import XCTest

/// What the phone shows for decisions only the host makes
/// (docs/test-plans/ios-host-outcomes.md, rows UI-1..UI-5). Demo data only; the
/// rigs are in Harness/App/DemoHostOutcomes.swift. The demo's computer is
/// "MacBook Pro".
@MainActor
final class HostOutcomesUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ arguments: [String], appearance: String = "light") {
        // Not about the phone split: pin it off (PhoneSplitUITests' "Try it" saves a split mode).
        let theme = appearance == "dark" ? "codegraff-dark" : "codegraff-light"
        app.launchArguments = ["-demo", "-phoneSplit", "off", "-route", "chat:chat-picker",
                               "-theme.mode", appearance, "-theme.\(appearance)", theme,
                               "-theme.followDesktop", "NO"] + arguments
        app.launch()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func option(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }

    private func startsWith(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    private var answeredText: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", "Answered")).firstMatch
    }

    /// UI-1: an answer the host hasn't confirmed reads as waiting on the host, never Answered.
    func testAnAnswerWaitsForTheHostInsteadOfReadingAnswered() {
        launch([])
        let local = option("Local device")
        XCTAssertTrue(local.waitForExistence(timeout: 8))
        local.tap()
        let outcome = element("question-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: 3), "the sent answer's card")
        XCTAssertTrue(outcome.label.contains("Waiting for MacBook Pro"), outcome.label)
        XCTAssertFalse(answeredText.exists, "the demo has no host to take the answer, so nothing may say Answered")
        capture("question-outcome-waiting")
    }

    /// UI-2: a rejected answer comes back with the host's reason and the options, ready to send again.
    func testARejectedAnswerComesBackWithTheHostsReason() {
        launch(["-demo-question-ledger", "rejected"])
        let outcome = element("question-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: 8))
        XCTAssertTrue(outcome.label.contains("MacBook Pro didn't take your answer: synthetic checkout could not be created."),
                      outcome.label)
        XCTAssertTrue(option("Local device").isHittable, "the question is open again")
        XCTAssertFalse(answeredText.exists)
        capture("question-outcome-rejected")
    }

    /// HB-19: the answer given back comes back picked, so VoiceOver reads it as selected and Submit sends it again.
    func testARejectedAnswerComesBackPicked() {
        launch(["-demo-question-ledger", "rejected"])
        let local = option("Local device")
        XCTAssertTrue(local.waitForExistence(timeout: 8))
        XCTAssertTrue(local.isSelected, "the answer given back is picked again")
        XCTAssertFalse(option("Space's device").isSelected)
        XCTAssertTrue(app.buttons["Submit"].isEnabled, "ready to send again")
    }

    /// UI-3: an applied answer reads Answered, from the ledger, after a relaunch.
    func testAnAppliedAnswerReadsAnsweredAfterARelaunch() {
        launch(["-demo-question-ledger", "applied"])
        let outcome = element("question-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: 8))
        XCTAssertTrue(outcome.label.hasPrefix("Answered"), outcome.label)
        XCTAssertFalse(option("Space's device").exists, "an applied answer is not offered again")
    }

    /// UI-4: an MCP server proposal is a read-only card naming the host, in light and dark.
    func testAProposalIsReadOnlyOnThePhoneAndNamesTheHost() {
        for appearance in ["light", "dark"] {
            launch(["-demo-mcp-proposal", "open"], appearance: appearance)
            let card = element("mcp-proposal-card")
            XCTAssertTrue(card.waitForExistence(timeout: 8), appearance)
            XCTAssertTrue(card.label.contains("notes-mcp"), card.label)
            XCTAssertTrue(card.label.contains("Only MacBook Pro can add this server"), card.label)
            // The panel labels its options "Add, 1" and "Don't add, 2".
            XCTAssertFalse(startsWith("Add").exists, "\(appearance): no Add on the phone")
            XCTAssertFalse(startsWith("Don't add").exists, "\(appearance): no Don't add on the phone")
            XCTAssertFalse(app.textFields["Or type your own answer"].exists, "\(appearance): no answer field")
            capture("mcp-proposal-open-\(appearance)")
            app.terminate()
        }
    }

    /// UI-5: a proposal the host decided shows the host's outcome; at the largest text size it still reads whole.
    func testADecidedProposalShowsTheHostsOutcomeAtTheLargestTextSize() {
        launch(["-demo-mcp-proposal", "declined",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let card = element("mcp-proposal-card")
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertTrue(card.label.contains("Not added: declined on MacBook Pro"), card.label)
        XCTAssertFalse(card.label.contains("Only MacBook Pro can add"), "decided: nothing left to answer")
        XCTAssertLessThanOrEqual(card.frame.maxX, app.frame.maxX + 1, "the card fits the width")
        XCTAssertGreaterThan(card.frame.height, 0)
        capture("mcp-proposal-declined-xxxl")
    }
}
