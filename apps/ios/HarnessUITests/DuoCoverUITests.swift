import XCTest

/// iPhone Duo's cover display (466 x 678 pt): the system's vertical bar takes an 84pt column on the trailing
/// side, so the chat has 382pt. The context card has to fit in what is left, the running turn's chips must
/// not float over the transcript's text, and the rows should use the width beside the bar. The first two hold
/// on any phone that has marked itself a Duo; the width check runs on the cover display only.
@MainActor
final class DuoCoverUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "phone layouts only")
        continueAfterFailure = false
    }

    /// A running turn (the pill row) with the context meter, on a device marked as a Duo.
    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-demo", "-phoneSplit", "off", "-foldableDevice", "YES", "-route", "chat:chat-veil",
                               "-demo-context", "-demo-agent-work"] + extra
        app.launch()
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// XCTest's typeText can switch to hardware input midway through a
    /// draft. Tap the software keys whose space these tests measure.
    private func typeCoverDraft(_ draft: String, in input: XCUIElement) {
        input.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let lesson = app.otherElements["UIContinuousPathIntroductionView"].firstMatch
        if lesson.exists {
            lesson.buttons["Continue"].tap()
            XCTAssertTrue(lesson.waitForNonExistence(timeout: 5))
        }
        for character in draft {
            keyboard.keys[character == " " ? "space" : String(character)].tap()
        }
        XCTAssertEqual(input.value as? String, draft)
    }

    /// While typing on the cover, the editor needs a row of its own above the controls.
    func testTypingKeepsComposerAndTranscriptInsideTheCover() throws {
        launch()
        let input = app.textViews["composer-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        let initialTranscriptX = element("transcript").frame.minX
        typeCoverDraft("Synthetic cover draft", in: input)
        let window = app.windows.firstMatch.frame
        let back = app.buttons["BackButton"]
        try XCTSkipUnless(window.width == 466 && back.exists && back.frame.minX > window.width - 84,
                          "the cover display's vertical bar only")
        let transcript = element("transcript")
        let send = app.buttons["composer-send"]
        let token = app.buttons["composer-token"]
        XCTAssertGreaterThanOrEqual(transcript.frame.minX, window.minX + 8,
                                    "composer expansion must not shift the whole transcript left")
        XCTAssertEqual(transcript.frame.minX, initialTranscriptX, accuracy: 0.5)
        let attach = app.buttons["Attach photos"]
        XCTAssertTrue(attach.isHittable)
        XCTAssertGreaterThanOrEqual(attach.frame.minX, window.minX + 16)
        XCTAssertGreaterThanOrEqual(input.frame.minX, window.minX + 16)
        XCTAssertLessThanOrEqual(send.frame.maxX, back.frame.minX - 8)
        XCTAssertTrue(input.isHittable)
        XCTAssertTrue(send.isHittable)
        XCTAssertTrue(token.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "duo-cover-typing-insets"
        shot.lifetime = .keepAlways
        add(shot)

        let mic = element("composer-voice")
        let keyboard = app.keyboards.firstMatch
        // XCTest can report a keyboard that is entirely below the window
        // when a hardware keyboard is connected.
        XCTAssertTrue(window.contains(keyboard.frame), "run with the software keyboard on screen")
        print("Cover editor \(input.frame), attach \(attach.frame), model \(token.frame), " +
              "mic \(mic.frame), send \(send.frame), keyboard \(keyboard.frame)")
        XCTAssertGreaterThanOrEqual(input.frame.width, 290, "the draft needs most of the cover width")
        XCTAssertGreaterThanOrEqual(token.frame.width, 100, "leave room for the model name")
        XCTAssertTrue(mic.isHittable)
        for control in [attach, token, mic, send] {
            XCTAssertGreaterThanOrEqual(control.frame.minY, input.frame.maxY - 0.5, control.identifier)
            XCTAssertLessThanOrEqual(control.frame.maxY, keyboard.frame.minY + 0.5, control.identifier)
        }
    }

    func testCoverDraftSurvivesOpeningAndClosingModelPicker() throws {
        launch()
        let input = app.textViews["composer-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        let window = app.windows.firstMatch.frame
        let back = app.buttons["BackButton"]
        try XCTSkipUnless(window.width == 466 && back.exists && back.frame.minX > window.width - 84,
                          "the cover display's vertical bar only")
        let draft = "Synthetic cover draft"
        typeCoverDraft(draft, in: input)
        XCTAssertTrue(window.contains(app.keyboards.firstMatch.frame))
        let token = app.buttons["composer-token"]
        XCTAssertTrue(token.isHittable)
        XCTAssertLessThanOrEqual(token.frame.maxY, app.keyboards.firstMatch.frame.minY)
        token.tap()
        let close = app.buttons["model-picker-confirm"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(close.label, "Close")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, draft)
        XCTAssertTrue(input.isHittable)
    }

    /// The card used to be 398pt whatever the screen. The system clamps the popover to the screen and centers
    /// the card in it, so "Context" started left of the screen and the counts were cut off on the right.
    func testContextCardFitsOnScreen() {
        launch(["-demo-context-card"])
        let card = element("context-card")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(card.frame.minX, window.minX, "card starts off screen: \(card.frame)")
        XCTAssertLessThanOrEqual(card.frame.maxX, window.maxX, "card ends off screen: \(card.frame)")
        for text in card.staticTexts.allElementsBoundByIndex where text.exists {
            XCTAssertTrue(card.frame.insetBy(dx: -1, dy: -1).contains(text.frame),
                          "\"\(text.label)\" \(text.frame) is cut off by the card \(card.frame)")
        }
        // Beside the cover display's vertical bar the card stays out of the bar's column.
        let back = app.buttons["BackButton"]
        let transcript = element("transcript")
        if back.exists, transcript.exists, back.frame.minX >= transcript.frame.maxX {
            XCTAssertLessThanOrEqual(card.frame.maxX, back.frame.minX)
        }
    }

    /// The pill row floated over the bottom of the transcript, and text showed through and between the chips.
    /// The transcript now ends above the row.
    func testTranscriptEndsAboveTheRunningTurnsChips() {
        launch()
        let pill = element("run-status-pill")
        XCTAssertTrue(pill.waitForExistence(timeout: 15))
        let transcript = element("transcript")
        XCTAssertTrue(transcript.exists)
        XCTAssertLessThanOrEqual(transcript.frame.maxY, pill.frame.minY + 0.5,
                                 "transcript \(transcript.frame) runs under the pill \(pill.frame)")
        let ring = element("context-ring")
        if ring.exists {
            XCTAssertLessThanOrEqual(transcript.frame.maxY, ring.frame.minY + 0.5)
        }
    }

    /// On the cover display the bar's column is the system's (84pt); the rows padded 20pt a side inside what
    /// was left, a 342pt column of the 466pt display. Beside the bar they keep 8pt to the safe edge.
    func testCoverRowsUseTheWidthBesideTheBar() throws {
        launch()
        let card = element("diff-summary-card")
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        let window = app.windows.firstMatch.frame
        let back = app.buttons["BackButton"]
        try XCTSkipUnless(window.width == 466 && back.exists && back.frame.minX > window.width - 84,
                          "the cover display's vertical bar only")
        XCTAssertGreaterThanOrEqual(card.frame.width, 348, "row column \(card.frame)")
        XCTAssertGreaterThanOrEqual(card.frame.minX, window.minX + 24, "keep a readable leading gutter")
        XCTAssertLessThanOrEqual(card.frame.maxX, back.frame.minX - 16, "row runs into the bar \(card.frame)")
    }
}
