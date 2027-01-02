import XCTest

@MainActor
final class MobilePolishTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ arguments: [String] = []) {
        // These cover the single-session layout. Pin the phone split off: PhoneSplitUITests' "Try it" saves a
        // split mode in the app's defaults, and a later run would rotate into a side-by-side split instead.
        app.launchArguments = ["-demo", "-phoneSplit", "off"] + arguments
        app.launch()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval = 5) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed)
    }

    private var composer: XCUIElement { app.descendants(matching: .any)["composer-input"].firstMatch }
    private var tail: XCUIElement {
        app.otherElements["transcript"].cells["a599#t1.0"].staticTexts.firstMatch
    }

    private func assertTapTarget(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(control.waitForExistence(timeout: 5), file: file, line: line)
        // Converting screen coordinates can return 43.999999999999986 for 44pt.
        let frame = control.frame
        XCTAssertGreaterThanOrEqual(min(frame.width, frame.height) + 0.0001, 44, control.label, file: file, line: line)
    }

    func testSessionAndComposerControlsHaveRoomToTap() {
        launch(["-route", "chat:chat-tabs", "-homeUiMode", "zen", "-demo-draft", "Show the changes and run the tests."])
        let mode = app.buttons["session-ui-mode"]
        let expand = app.buttons["composer-expand"]
        let model = app.buttons["GPT-5.6-Terra"]
        waitUntilHittable(expand)
        capture("conversation-draft")
        for control in [mode, expand, model, app.buttons["High"], app.buttons["composer-send"]] {
            assertTapTarget(control)
        }
        XCTAssertLessThanOrEqual(app.buttons["session-header"].frame.maxX, mode.frame.minX)
        XCTAssertLessThanOrEqual(composer.frame.maxX, expand.frame.minX)
        mode.tap()
        waitUntilHittable(model)
        XCTAssertEqual(composer.value as? String, "Show the changes and run the tests.")
    }

    func testLargeTextKeepsTheReasoningTierAndAnswerFieldClearOfActions() {
        let large = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        launch(large + ["-route", "chat:chat-tabs", "-demo-draft", "Show the changes and run the tests."])
        let tier = app.buttons["High"]
        let mic = app.descendants(matching: .any)["composer-voice"].firstMatch
        waitUntilHittable(mic)
        assertTapTarget(tier)
        XCTAssertTrue(tier.frame.maxX <= mic.frame.minX || tier.frame.maxY <= mic.frame.minY)
        tier.tap()
        XCTAssertTrue(app.buttons["reasoning-picker-confirm"].waitForExistence(timeout: 5))

        launch(large + ["-route", "chat:chat-picker"])
        let answer = app.textFields["Or type your own answer"]
        waitUntilHittable(answer)
        XCTAssertLessThanOrEqual(answer.frame.maxY, app.buttons["Submit"].frame.minY)
    }

    func testQuestionControlsHaveRoomToTap() {
        launch(["-route", "chat:chat-picker"])
        let option = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Local device")).firstMatch
        waitUntilHittable(option)
        capture("question-controls")
        for control in [app.buttons["question-dismiss"], option, app.buttons["Submit"]] {
            assertTapTarget(control)
        }
    }

    func testHomeHeadingSharesToolbarAndListControlsHaveRoomToTap() {
        launch(["-homeUiMode", "zen", "-sethomefilter", "", "-archivedHidden.v1", "<array/>"])
        let newSession = app.buttons["new-session"]
        XCTAssertTrue(newSession.waitForExistence(timeout: 10))
        let heading = app.staticTexts["Sessions"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        // The toolbar can otherwise compress the heading into one icon slot ("Se…").
        XCTAssertGreaterThan(heading.frame.width, 80)
        XCTAssertEqual(heading.frame.midY, newSession.frame.midY, accuracy: 4)
        XCTAssertLessThan(heading.frame.maxX, newSession.frame.minX)

        for id in ["home-customize-parts", "Collapse archived"] {
            assertTapTarget(app.buttons[id])
        }
        capture("home-sessions")
        app.buttons["Collapse archived"].tap()
        XCTAssertTrue(app.buttons["Expand archived, 2 sessions"].waitForExistence(timeout: 5))
    }

    func testImmediateScrollAfterRepeatedSessionOpens() {
        launch(["-route", "chat:chat-tabs", "-huge"])
        let transcript = app.otherElements["transcript"]
        for cycle in 0..<3 {
            if cycle > 0 {
                app.navigationBars.buttons.firstMatch.tap()
                app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Tool group header colors")).firstMatch.tap()
            }
            for direction in [1.0, -1.0, 1.0, -1.0] {
                let start = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: direction > 0 ? 0.3 : 0.8))
                let end = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: direction > 0 ? 0.8 : 0.3))
                start.press(forDuration: 0.01, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
                let viewport = transcript.frame
                let visible = transcript.staticTexts.allElementsBoundByIndex.filter {
                    $0.frame.intersects(viewport) && $0.frame.height > 0
                }
                XCTAssertGreaterThan(visible.map { min($0.frame.maxY, viewport.maxY) }.max() ?? 0,
                                     viewport.midY, "A scroll must not leave the lower half of the transcript blank")
            }
            capture("early-scroll-\(cycle)")
        }
    }

    func testCanReadHistoryDuringStreamingAndExplicitlyJumpBack() {
        launch(["-route", "chat:chat-tabs", "-huge", "-slowstream", "-longreply"])
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        composer.tap()
        composer.typeText("Synthetic streaming scroll check.")
        app.buttons["composer-send"].tap()
        let reply = app.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Here’s how")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        reply.tap() // Dismiss keyboard before the history pan.
        let transcript = app.otherElements["transcript"]
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.3))
            .press(forDuration: 0.05,
                   thenDragTo: transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.85)),
                   withVelocity: .slow, thenHoldForDuration: 0)
        let jump = app.buttons["jump-to-latest"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "A history pan must release follow while the reply streams")
        let anchor = transcript.cells.allElementsBoundByIndex.first {
            $0.frame.minY > transcript.frame.minY + 50 && $0.frame.maxY < transcript.frame.maxY - 50
        }
        XCTAssertNotNil(anchor)
        let initialY = anchor?.frame.minY ?? 0
        capture("streaming-history-reader")
        Thread.sleep(forTimeInterval: 2) // Several more offline streaming deltas.
        XCTAssertTrue(jump.exists, "Incoming deltas must not rearm follow")
        if let anchor {
            XCTAssertTrue(anchor.exists)
            XCTAssertEqual(anchor.frame.minY, initialY, accuracy: 4, "Streaming must preserve the reader anchor")
        }
        capture("streaming-history-anchor-retained")
        jump.tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: jump)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        capture("streaming-explicit-jump-restored")
    }

    func testLongUserMessageShowMoreAndLess() {
        launch(["-route", "chat:chat-tabs", "-longprompt"])
        let more = app.buttons["Show more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        capture("user-message-collapsed")
        more.tap()
        let less = app.buttons["Show less"]
        capture("user-message-expanded")
        for _ in 0..<5 where !less.isHittable { app.otherElements["transcript"].swipeUp() }
        waitUntilHittable(less)
        less.tap()
        waitUntilHittable(more)
        capture("user-message-recollapsed")
        more.tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Tool group header colors")).firstMatch.tap()
        waitUntilHittable(less)
        capture("user-message-expanded-reopen")
        less.tap()
        waitUntilHittable(more)
    }

    func testStreamingComposerAndCancelledBackSwipeKeepTranscriptVisible() {
        launch(["-route", "chat:chat-tabs", "-slowstream"])
        composer.tap()
        composer.typeText("Check keyboard and navigation transitions.")
        app.buttons["composer-send"].tap()
        let reply = app.textViews.containing(NSPredicate(format: "label CONTAINS %@", "streamed reply renders on this device")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 8))
        func visibleReply() -> XCUIElement? {
            app.otherElements["transcript"].textViews.allElementsBoundByIndex.last {
                $0.label != "Check keyboard and navigation transitions." && $0.isHittable
            }
        }
        func waitForVisibleReply() {
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                visibleReply() != nil
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 5), .completed)
        }
        for cycle in 0..<3 {
            waitUntilHittable(app.keyboards.firstMatch)
            waitForVisibleReply()
            capture("stream-keyboard-\(cycle)")
            visibleReply()!.tap()
            // A slow, short edge swipe is cancelled, returning to this session.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
                .press(forDuration: 0.05,
                       thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.5)),
                       withVelocity: .slow, thenHoldForDuration: 0.4)
            XCTAssertTrue(composer.exists)
            waitForVisibleReply()
            capture("cancelled-back-swipe-\(cycle)")
            composer.tap()
            waitForVisibleReply()
        }
    }

    func testSendClearsComposerAndKeepsTheNextDraft() {
        launch(["-route", "chat:chat-tabs", "-slowstream"])
        composer.tap()
        let send = app.buttons["composer-send"]
        for (cycle, prompt) in ["Fix teh flicker", "A multiline draft\nwith another line", "Keep emoji 👋🏽 and 你好"].enumerated() {
            if cycle > 0 {
                // A message sent during a reply joins the host's queue, which the offline demo does not have:
                // the composer keeps that draft. Send each prompt once the previous slow reply has settled
                // (the empty composer's button turns from Stop back to Send).
                let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Send message"),
                                                        object: send)
                XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 45), .completed)
            }
            composer.typeText(prompt)
            XCTAssertEqual(composer.value as? String, prompt)
            send.tap()
            let cleared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                (self.composer.value as? String ?? "").isEmpty
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 3), .completed)
            waitUntilHittable(app.keyboards.firstMatch)
            let next = "Next draft \(cycle)"
            composer.typeText(next)
            XCTAssertEqual(composer.value as? String, next)
            capture("sent-cleared-next-draft-\(cycle)")
            composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: next.count))
        }
    }

    func testGlassProjectSelectorSelectionAndDismissal() {
        launch(["-homeUiMode", "developer", "-homeUiPartOverrides", "", "-sethomefilter", ""])
        let filter = app.buttons["space-filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        for (index, project) in ["harness", "edge", "All projects", "harness", "All projects"].enumerated() {
            filter.tap()
            if index == 0 { capture("project-menu") }
            // A row's label carries its owning device ("harness, @ MacBook Pro"), so look for the row inside the
            // open menu.
            let choice = app.collectionViews.buttons.matching(NSPredicate(
                format: "label == %@ OR label BEGINSWITH %@", project, "\(project), ")).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 3))
            choice.tap()
            XCTAssertTrue(filter.waitForExistence(timeout: 3))
            capture("filter-selection-\(index)-\(project)")
            filter.tap()
            app.tapCoordinate(x: 0.8, y: 0.7)
            XCTAssertTrue(filter.exists)
            capture("filter-dismiss-\(index)")
        }
    }

    func testGlassComposerInLightMode() { checkGlassComposer(mode: "light") }
    func testGlassComposerInDarkMode() { checkGlassComposer(mode: "dark") }

    // Tap actual keys. typeText bypasses the keyboard's word replacements.
    private func tapKey(_ label: String, on keyboard: XCUIElement) {
        let match = NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@", label, label)
        let key = keyboard.keys.matching(match).firstMatch
        if key.exists && key.isHittable {
            key.tap()
        } else {
            let button = keyboard.buttons.matching(match).firstMatch
            XCTAssertTrue(button.isHittable, "No software key for \(label)")
            button.tap()
        }
    }

    private func typeOpeningWord(_ word: String) -> XCUIElement {
        launch(["-route", "chat:chat-tabs", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"])
        waitUntilHittable(composer, timeout: 12)
        XCTAssertTrue((composer.value as? String ?? "").isEmpty)
        composer.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let lesson = app.otherElements["UIContinuousPathIntroductionView"].firstMatch
        if lesson.exists {
            lesson.buttons["Continue"].tap()
            XCTAssertTrue(lesson.waitForNonExistence(timeout: 5))
        }
        XCTAssertGreaterThan(keyboard.frame.height, 135)
        for letter in word { tapKey(String(letter), on: keyboard) }
        XCTAssertEqual(composer.value as? String, word)
        return keyboard
    }

    private func dismissAndCheckDraft(_ expected: String, keyboard: XCUIElement) {
        let start = composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, expected)
        XCTAssertFalse(app.buttons["composer-spelling"].exists)
    }

    func testComposerSpellingBeforeSpace() {
        for word in ["Hello", "Help", "Helllo"] {
            let keyboard = typeOpeningWord(word)
            let choice = app.buttons["composer-spelling"]
            if word == "Helllo" {
                capture("glass-spelling-before-space")
                assertTapTarget(choice)
                XCTAssertEqual(choice.label, "Use Hello")
                choice.tap()
                XCTAssertTrue(choice.waitForNonExistence(timeout: 3))
                XCTAssertEqual(composer.value as? String, "Hello")
            } else {
                XCTAssertFalse(choice.exists, word)
            }
            XCTAssertTrue(keyboard.isHittable)
            tapKey("space", on: keyboard)
            XCTAssertFalse(choice.exists, word)
            dismissAndCheckDraft(word == "Help" ? "Help " : "Hello ", keyboard: keyboard)
            app.terminate()
        }
    }

    func testComposerSpellingAfterSpace() throws {
        let keyboard = typeOpeningWord("Helo")
        let choice = app.buttons["composer-spelling"]
        capture("glass-spelling-before")
        waitUntilHittable(choice)
        XCTAssertEqual(choice.label, "Use Hello")
        tapKey("space", on: keyboard)
        // The English keyboard can replace Helo with Help. A gray inline
        // prediction can follow the space in the accessibility value.
        let draft = try XCTUnwrap(composer.value as? String)
        XCTAssertTrue(draft.hasPrefix("Help ") || draft.hasPrefix("Helo "), draft)
        capture("glass-spelling-after-space")
        assertTapTarget(choice)
        XCTAssertEqual(choice.label, "Use Hello")
        choice.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 3))
        XCTAssertTrue(keyboard.isHittable)
        XCTAssertTrue(try XCTUnwrap(composer.value as? String).hasPrefix("Hello "))
        // The next real key must land after the original separator without refocusing.
        tapKey("z", on: keyboard)
        dismissAndCheckDraft("Hello z", keyboard: keyboard)
    }

    private func checkGlassComposer(mode: String) {
        launch(["-route", "chat:chat-tabs", "-huge", "-theme.mode", mode,
                "-theme.light", "codegraff-light", "-theme.dark", "codegraff-dark"])
        waitUntilHittable(tail, timeout: 12)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture("glass-\(mode)-idle")

        let transcript = app.otherElements["transcript"]
        scrollIntoHistory(transcript)
        let jump = app.buttons["jump-to-latest"]
        waitUntilHittable(jump)
        composer.tap()
        let keyboard = app.keyboards.firstMatch
        waitUntilHittable(keyboard)
        let draft = "Can we keep the keyboard open\nwhile reviewing these changes?"
        composer.typeText(draft)
        let send = app.buttons["composer-send"]
        waitUntilHittable(send)
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(jump.isHittable)
        XCTAssertEqual(composer.value as? String, draft)
        capture("glass-\(mode)-keyboard")
        XCTAssertLessThanOrEqual(composer.frame.maxY, send.frame.minY + 1)
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 1)
        XCTAssertGreaterThanOrEqual(send.frame.height, 44 - 0.01)

        jump.tap()
        waitUntilHittable(tail)
        XCTAssertTrue(keyboard.isHittable)
        XCTAssertLessThanOrEqual(tail.frame.maxY, transcript.frame.maxY + 1)
        XCTAssertLessThanOrEqual(transcript.frame.maxY, composer.frame.minY + 1)
        XCTAssertEqual(composer.value as? String, draft)
        capture("glass-\(mode)-latest")

        tail.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, draft)
        XCTAssertTrue(send.isHittable)
        capture("glass-\(mode)-dismissed")
    }

    func testJumpToLatestWithKeyboardUpPreservesTheDraftAndFocus() {
        launch(["-route", "chat:chat-tabs", "-huge"])
        waitUntilHittable(tail, timeout: 8)
        let transcript = app.otherElements["transcript"]
        scrollIntoHistory(transcript)
        let jump = app.buttons["jump-to-latest"]
        XCTAssertTrue(jump.waitForExistence(timeout: 3))
        composer.tap()
        waitUntilHittable(app.keyboards.firstMatch)
        let draft = "A synthetic draft\nwith a second line\nand a third"
        composer.typeText(draft)
        waitUntilHittable(jump)
        XCTAssertFalse(tail.isHittable, "The test must not already be at the end")
        capture("jump-with-keyboard-before-tap")

        jump.tap()
        waitUntilHittable(tail)
        XCTAssertLessThanOrEqual(tail.frame.maxY, transcript.frame.maxY + 1)
        XCTAssertTrue(app.keyboards.firstMatch.isHittable)
        XCTAssertEqual(composer.value as? String, draft)
        composer.typeText("!")
        XCTAssertEqual(composer.value as? String, draft + "!")
        capture("jump-with-keyboard-after-tap")
    }

    func testJumpToLatestDoesNotCoverTranscript() {
        launch(["-route", "chat:chat-tabs", "-huge"])
        waitUntilHittable(tail, timeout: 8)
        let transcript = app.otherElements["transcript"]
        scrollIntoHistory(transcript)
        let jump = app.buttons["jump-to-latest"]
        waitUntilHittable(jump)
        capture("jump-placement")
        XCTAssertGreaterThanOrEqual(jump.frame.height, 44)
        XCTAssertGreaterThanOrEqual(jump.frame.minY, transcript.frame.maxY - 1,
                                    "Jump belongs in composer chrome, outside the transcript")
        jump.tap()
        waitUntilHittable(tail)
    }

    private func scrollIntoHistory(_ transcript: XCUIElement) {
        for _ in 0..<2 {
            let start = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.3))
            let end = transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.8))
            start.press(forDuration: 0.03, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
    }

    func testHugeTranscriptKeyboardFoldsAndWarmReopen() {
        launch(["-route", "chat:chat-tabs", "-huge"])
        XCTAssertTrue(tail.waitForExistence(timeout: 8))
        waitUntilHittable(tail)
        capture("huge-transcript")
        composer.tap()
        XCTAssertTrue(app.buttons["Attach photos"].waitForExistence(timeout: 3))
        XCTAssertLessThanOrEqual(tail.frame.maxY, composer.frame.minY)
        capture("huge-keyboard")
        composer.typeText("A multiline draft\nwith a second line\nand a third line\nand another line to grow the composer.")
        waitUntilHittable(tail)
        XCTAssertLessThanOrEqual(tail.frame.maxY, composer.frame.minY)
        capture("multiline-composer")
        // Read history and return with the real scroll gesture / jump button.
        tail.tap() // Dismiss keyboard before measuring a history drag.
        let transcript = app.otherElements["transcript"]
        for _ in 0..<2 {
            transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0.05, thenDragTo: transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        }
        let jump = app.buttons["jump-to-latest"]
        XCTAssertTrue(jump.waitForExistence(timeout: 3))
        jump.tap()
        waitUntilHittable(tail)
        capture("jump-restored")
        for index in 0..<3 {
            app.navigationBars.buttons.firstMatch.tap()
            let session = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Tool group header colors")).firstMatch
            XCTAssertTrue(session.waitForExistence(timeout: 3))
            session.tap()
            XCTAssertTrue(tail.waitForExistence(timeout: 5))
            waitUntilHittable(tail)
            capture("warm-reopen-\(index)")
        }
    }

    func testDelayedHydrationWithoutScrolling() {
        launch(["-route", "chat:chat-tabs", "-huge", "-hydrate-late"])
        XCTAssertTrue(tail.waitForExistence(timeout: 8))
        waitUntilHittable(tail)
        capture("delayed-hydration")
    }

    func testToolGroupRepeatedOpenAndClose() {
        launch(["-route", "chat:chat-tabs"])
        let group = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Ran 2 commands")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        let detail = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "cargo test")).firstMatch
        for cycle in 0..<3 {
            group.tap()
            XCTAssertEqual(group.value as? String, "Expanded")
            XCTAssertTrue(detail.exists)
            if cycle == 0 { capture("tool-group-expanded") }
            group.tap()
            XCTAssertEqual(group.value as? String, "Collapsed")
            let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: detail)
            XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 2), .completed)
            if cycle == 0 { capture("tool-group-collapsed") }
        }
        XCTAssertTrue(composer.isHittable)
    }

    func testToolRailAndComposerPicker() {
        launch(["-route", "chat:chat-tabs"])
        let group = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Ran 2 commands")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        group.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "cargo test")).firstMatch.exists)
        capture("tool-activity")
        composer.tap()
        let model = app.buttons["GPT-5.6-Terra"]
        XCTAssertTrue(model.waitForExistence(timeout: 3))
        model.tap()
        capture("model-picker")
        app.swipeDown()
        XCTAssertTrue(composer.waitForExistence(timeout: 3))
        capture("composer-after-picker")
    }

    func testQuestionPanelAndNewSessionFlow() {
        launch(["-route", "chat:chat-picker"])
        let customAnswer = app.textFields["Or type your own answer"]
        XCTAssertTrue(customAnswer.waitForExistence(timeout: 5))
        capture("question-panel")
        customAnswer.tap()
        customAnswer.typeText("Use the owning device.")
        XCTAssertTrue(app.buttons["Submit"].isHittable)
        capture("question-keyboard")
        app.navigationBars.buttons.firstMatch.tap()
        let create = app.buttons["New session"]
        XCTAssertTrue(create.waitForExistence(timeout: 3))
        create.tap()
        let project = app.buttons["new-session-space-space-harness"]
        XCTAssertTrue(project.waitForExistence(timeout: 3))
        project.tap()
        XCTAssertTrue(app.buttons["composer-send"].waitForExistence(timeout: 3))
        capture("new-session")
    }

    func testLocalSendRunwayAndLandscape() {
        launch(["-route", "chat:chat-tabs", "-homeUiMode", "developer", "-homeUiPartOverrides", ""])
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText("Please verify the mobile layout.")
        app.buttons["composer-send"].tap()
        let reply = app.textViews.containing(NSPredicate(format: "label CONTAINS %@", "streamed reply renders on this device")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 8))
        capture("runway-streaming")
        let completedTail = app.textViews.containing(NSPredicate(format: "label CONTAINS %@", "When the turn settles")).firstMatch
        XCTAssertTrue(completedTail.waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.frame.width > self.app.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 5), .completed)
        Thread.sleep(forTimeInterval: 1) // Let the keyboard finish its rotation animation.
        waitUntilHittable(composer)
        let send = app.buttons["composer-send"]
        waitUntilHittable(send)
        XCTAssertLessThanOrEqual(send.frame.maxY, app.keyboards.firstMatch.frame.minY + 2)
        XCTAssertFalse(app.buttons["chip-new-terminal"].exists)
        capture("landscape-streaming")
        XCTAssertTrue(app.buttons["session-back"].isHittable)
        XCTAssertTrue(app.buttons["session-ui-mode"].isHittable)
        let viewport = app.otherElements["transcript"].frame
        XCTAssertGreaterThan(viewport.height, 20)
        XCTAssertGreaterThanOrEqual(viewport.intersection(completedTail.frame).height, 14)
        XCTAssertLessThanOrEqual(completedTail.frame.maxY, viewport.maxY + 2)
        XCUIDevice.shared.orientation = .portrait
        let portrait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.app.frame.height > self.app.frame.width
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [portrait], timeout: 5), .completed)
        Thread.sleep(forTimeInterval: 1)
        waitUntilHittable(composer)
        capture("portrait-restored")
    }
}

private extension XCUIApplication {
    func tapCoordinate(x: CGFloat, y: CGFloat) {
        coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }
}
