import UIKit
import XCTest
@testable import Harness

@MainActor
final class TranscriptPresentationTests: XCTestCase {
    func testReattachedStreamingTextStartsVisibleAndOnlyNewTextFades() {
        let registry = VeilStore()
        let first = registry.veil(for: "row", seededLength: 80)
        XCTAssertTrue(first.segments(totalLength: 80).allSatisfy { $0.alpha == 1 })
        first.noteLength(100)
        XCTAssertEqual(first.segments(totalLength: 100).first?.alpha, 1)
        XCTAssertTrue(first.isFading)
        let reattached = VeilStore().veil(for: "row", seededLength: 100)
        XCTAssertTrue(reattached.segments(totalLength: 100).allSatisfy { $0.alpha == 1 })
        XCTAssertFalse(reattached.isFading)
    }

    func testNewSuffixIsRegisteredBeforeItsFirstRender() {
        let registry = VeilStore()
        let initial = registry.veil(for: "row", seededLength: 5)
        let updated = registry.veil(for: "row", seededLength: 10)
        XCTAssertTrue(initial === updated)
        let segments = updated.segments(totalLength: 10)
        XCTAssertEqual(segments.first?.range, 0..<5)
        XCTAssertEqual(segments.first?.alpha, 1)
        XCTAssertEqual(segments.last?.range, 5..<10)
        XCTAssertGreaterThanOrEqual(segments.last!.alpha, 0.65)
        XCTAssertTrue(registry.veil(for: "row", seededLength: 10) === updated)
    }

    func testNewWordsStartReadableAndFadeSmoothlyWithin120Milliseconds() throws {
        var now: Double = 0
        let veil = RowVeil(seededLength: 4, clock: { now })
        veil.noteLength(9)
        var previous: Double = 0
        for time in stride(from: 0, through: 120, by: 8) {
            now = Double(time)
            let segments = veil.segments(totalLength: 9)
            let alpha = try XCTUnwrap(segments.first { $0.range.contains(4) }).alpha
            XCTAssertEqual(segments.first?.alpha, 1)
            XCTAssertGreaterThanOrEqual(alpha, 0.65)
            XCTAssertLessThanOrEqual(alpha, 1)
            XCTAssertGreaterThanOrEqual(alpha, previous)
            if time == 8 {
                XCTAssertGreaterThan(alpha, previous, "the first frame should already be brightening")
                XCTAssertLessThan(alpha, 1, "keep a gradual arrival")
            }
            previous = alpha
        }
        XCTAssertEqual(previous, 1)
        XCTAssertFalse(veil.isFading)
    }

    func testFastBurstsNeverExtendAnEarlierWordsDeadline() {
        var now: Double = 0
        let seed = 3
        let count = 48
        let length = seed + count
        let veil = RowVeil(seededLength: seed, clock: { now })
        // One character every 5 ms for 240 ms. The first half must finish
        // while the second half is still arriving.
        for tick in 0..<count {
            now = Double(tick * 5)
            veil.noteLength(seed + tick + 1)
        }
        let segments = veil.segments(totalLength: length)
        XCTAssertEqual(segments.flatMap { $0.range }, Array(0..<length))
        XCTAssertTrue(segments.allSatisfy { $0.alpha >= 0.65 })
        let due = seed + count / 2
        XCTAssertTrue(segments.filter { $0.range.lowerBound < due }.allSatisfy { $0.alpha == 1 })
        now += 120
        XCTAssertFalse(veil.isFading)
        XCTAssertTrue(veil.segments(totalLength: length).allSatisfy { $0.alpha == 1 })
        veil.noteLength(length + 1)
        let resumed = veil.segments(totalLength: length + 1)
        XCTAssertEqual(resumed.flatMap { $0.range }, Array(0..<(length + 1)))
        XCTAssertTrue(resumed.filter { $0.range.lowerBound < length }.allSatisfy { $0.alpha == 1 })
    }

    /// MarkdownRowView passes no veil for Reduce Motion, even when text is streaming.
    func testUnveiledTextUsesFullStyleOpacityImmediately() throws {
        let runs = [InlineRun(text: "Read ", style: .plain),
                    InlineRun(text: "now", style: InlineStyle(code: true))]
        let text = runs.selectableAttributed(veil: nil)
        XCTAssertEqual(text.string, "Read now")
        for (index, base) in [(0, UIColor(Theme.text)), (5, UIColor(Theme.inlineCodeText))] {
            let color = try XCTUnwrap(text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? UIColor)
            XCTAssertEqual(color.cgColor.alpha, base.cgColor.alpha, accuracy: 0.001)
        }
    }

    func testTurningReduceMotionOffMidReplyKeepsVisibleWordsBright() throws {
        let registry = VeilStore()
        let first = "Hello"
        let visible = first + " 👋🏽 שלום"
        XCTAssertNotNil(registry.veil(for: "row", seededLength: first.count, reduceMotion: false))
        XCTAssertNil(registry.veil(for: "row", seededLength: visible.count, reduceMotion: true))

        let resumed = try XCTUnwrap(registry.veil(for: "row", seededLength: visible.count, reduceMotion: false))
        XCTAssertFalse(resumed.isFading)
        XCTAssertTrue(resumed.segments(totalLength: visible.count).allSatisfy { $0.alpha == 1 })

        let total = visible.count + 1
        let appended = try XCTUnwrap(registry.veil(for: "row", seededLength: total, reduceMotion: false))
        let segments = appended.segments(totalLength: total)
        XCTAssertEqual(segments.map(\.range), [0..<visible.count, visible.count..<total])
        XCTAssertEqual(segments.first?.alpha, 1)
        XCTAssertLessThan(try XCTUnwrap(segments.last).alpha, 1)
    }

    func testVisibleSuffixNeverDimsAcrossBurstsOrMarkdownLengthChanges() {
        var now: Double = 1000
        let veil = RowVeil(seededLength: 5, clock: { now })
        veil.noteLength(10)
        var alpha: Double = 0
        for length in [10, 15, 13, 18, 25, 24, 30] {
            now += 40
            veil.noteLength(length)
            let segments = veil.segments(totalLength: length)
            XCTAssertEqual(segments.flatMap { $0.range }, Array(0..<length))
            let next = segments.first { $0.range.contains(7) }!.alpha
            XCTAssertGreaterThanOrEqual(next, alpha)
            alpha = next
        }
        now += 2000
        XCTAssertFalse(veil.isFading)
        XCTAssertTrue(veil.segments(totalLength: 30).allSatisfy { $0.alpha == 1 })
    }

    func testSubagentControlChipsHideWorkerNumbers() {
        let cases = [
            ("Wait for agent 1", "Waiting on"),
            ("Wait for agent 7: Audit login", "Waiting on"),
            ("Wait for agents", "Waiting on"),
            ("agent_output", "Waiting on"),
            ("Message agent 2", "Message"),
            ("Message agent 2: Audit login", "Message"),
            ("Message agent", "Message"),
            ("Send agent message", "Message"),
            ("agent_message", "Message"),
            ("Resume agent", "Resume"),
            ("Resume agent 3", "Resume"),
            ("subagent_resume", "Resume"),
            ("Close agent", "Close"),
            ("Close agent 4", "Close"),
        ]
        for (name, label) in cases {
            let call = RenderToolCall(tag: "unknown", fields: ["name": name])
            XCTAssertEqual(call.chipLabel, label, name)
            XCTAssertEqual(call.chipDetail, "subagent", name)
            XCTAssertEqual(call.string("name"), name)
        }
        let ordinary = RenderToolCall(tag: "unknown", fields: ["name": "Message agentic service"])
        XCTAssertEqual(ordinary.chipLabel, "Tool")
        XCTAssertEqual(ordinary.chipDetail, "Message agentic service")
    }

    func testRestartNoticesMatchTheSharedPresentationVector() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("apps/parity/vectors/restart-notices.json"))
        let vector = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let labels = try XCTUnwrap(vector["labels"] as? [String: String])
        for item in try XCTUnwrap(vector["cases"] as? [[String: Any]]) {
            let message = try XCTUnwrap(item["message"] as? String)
            let expected = item["expect"] as? String
            let notice = RunErrors.restartNotice(message)
            XCTAssertEqual(notice?.rawValue, expected, message)
            let chip = ErrorChipView(message: message)
            XCTAssertEqual(chip.isNotice, expected != nil, message)
            XCTAssertEqual(chip.label, expected.flatMap { labels[$0] } ?? "Error", message)
            if let notice { XCTAssertEqual(notice.label, labels[notice.rawValue], message) }
        }
    }

    func testTypedAuthenticationFailuresKeepTheirErrorPresentation() {
        let message = "Harness updated to v0.2.190 — picking this run back up"
        let typed = ErrorChipView(message: message, allowNotice: false)
        XCTAssertFalse(typed.isNotice)
        XCTAssertEqual(typed.label, "Error")
        let auth = ErrorChipView(message: "Authentication failed", problem: .signedOut)
        XCTAssertFalse(auth.isNotice)
        XCTAssertEqual(auth.label, "Signed out")
    }

    func testDesktopUserMessageCollapseThresholds() {
        XCTAssertFalse(UserBubble.needsCollapse("A short prompt."))
        XCTAssertFalse(UserBubble.needsCollapse(String(repeating: "x", count: 400)))
        XCTAssertTrue(UserBubble.needsCollapse(String(repeating: "x", count: 401)))
        XCTAssertTrue(UserBubble.needsCollapse((1...6).map(String.init).joined(separator: "\n")))
    }
}
