// What the phone shows after a computer refuses (or never answers) a request
// it made: closing or resizing a host terminal (#427, #428), typing into a
// localhost page (#439), shutting down or typing on a simulator (#440, #442).
// Each rule is a pure value here; on main the views decided inline and
// assumed success.

import XCTest
@testable import Harness

@MainActor
final class RefusedRequestOutcomesTests: XCTestCase {
    // MARK: #427 terminal close

    func testOnlyAConfirmedCloseRemovesTheTerminal() {
        XCTAssertEqual(TerminalCloseOutcome(error: nil), .closed)
        XCTAssertEqual(TerminalCloseOutcome(error: RelayError.rpc("Terminal not found")), .closed,
                       "the host no longer has it: an earlier close went through")
        XCTAssertEqual(TerminalCloseOutcome(error: RelayError.rpc("Remote control is off on this computer.")),
                       .refused("Remote control is off on this computer."))
        XCTAssertEqual(TerminalCloseOutcome(error: RelayError.hostOffline), .notSent("The device is offline"))
        XCTAssertEqual(TerminalCloseOutcome(error: RelayError.notConnected), .notSent("Not connected to the device"))
        XCTAssertEqual(TerminalCloseOutcome(error: RelayError.timeout), .unconfirmed("The device didn't respond"))
    }

    func testARefusedCloseSaysTheShellIsStillRunning() {
        XCTAssertNil(TerminalCloseOutcome.closed.message(deviceName: "Studio"))
        XCTAssertEqual(TerminalCloseOutcome.refused("Remote control is off on this computer.").message(deviceName: "Studio"),
                       "Studio didn't close this terminal: Remote control is off on this computer. It's still running.")
        XCTAssertEqual(TerminalCloseOutcome.notSent("The device is offline").message(deviceName: "Studio"),
                       "Couldn't close this terminal: The device is offline. It's still running on Studio.")
        XCTAssertEqual(TerminalCloseOutcome.unconfirmed("The device didn't respond").message(deviceName: "Studio"),
                       "Couldn't confirm this terminal closed: The device didn't respond. It may still be running on Studio.")
    }

    // MARK: #428 terminal resize

    private typealias Size = TerminalSizeSync.Size

    func testTheGridTakesOnlyASizeTheHostConfirmed() {
        var sync = TerminalSizeSync(host: Size(cols: 80, rows: 24))
        XCTAssertEqual(sync.request(Size(cols: 60, rows: 30)), Size(cols: 60, rows: 30))
        XCTAssertEqual(sync.host, Size(cols: 80, rows: 24), "asking is not the host resizing")
        XCTAssertNil(sync.finished(Size(cols: 60, rows: 30), failure: "Remote control is off"))
        XCTAssertEqual(sync.host, Size(cols: 80, rows: 24), "a refused resize leaves phone and host at one size")
        XCTAssertEqual(sync.failure, "Remote control is off")
    }

    func testARefusedSizeCanBeAskedForAgain() {
        var sync = TerminalSizeSync(host: Size(cols: 80, rows: 24))
        _ = sync.request(Size(cols: 60, rows: 30))
        _ = sync.finished(Size(cols: 60, rows: 30), failure: "The device didn't respond")
        // The same size again (main skipped it because the phone's grid already had it).
        XCTAssertEqual(sync.request(Size(cols: 60, rows: 30)), Size(cols: 60, rows: 30))
        XCTAssertNil(sync.finished(Size(cols: 60, rows: 30), failure: nil))
        XCTAssertEqual(sync.host, Size(cols: 60, rows: 30))
        XCTAssertNil(sync.failure)
        XCTAssertNil(sync.request(Size(cols: 60, rows: 30)), "the host already has it")
        // Retry after a refusal resends the wanted size.
        _ = sync.request(Size(cols: 100, rows: 40))
        _ = sync.finished(Size(cols: 100, rows: 40), failure: "offline")
        XCTAssertEqual(sync.retry(), Size(cols: 100, rows: 40))
    }

    func testAnOlderReplyCantUndoANewerSize() {
        var sync = TerminalSizeSync(host: Size(cols: 80, rows: 24))
        XCTAssertEqual(sync.request(Size(cols: 60, rows: 30)), Size(cols: 60, rows: 30))
        XCTAssertNil(sync.request(Size(cols: 70, rows: 30)), "one resize in flight at a time")
        XCTAssertNil(sync.request(Size(cols: 90, rows: 30)))
        XCTAssertEqual(sync.finished(Size(cols: 60, rows: 30), failure: nil), Size(cols: 90, rows: 30),
                       "the newest size goes next")
        XCTAssertEqual(sync.host, Size(cols: 60, rows: 30))
        XCTAssertNil(sync.finished(Size(cols: 70, rows: 30), failure: nil), "a reply for a size never sent is ignored")
        XCTAssertNil(sync.finished(Size(cols: 90, rows: 30), failure: nil))
        XCTAssertEqual(sync.host, Size(cols: 90, rows: 30))
        // A refused size the view has since moved on from doesn't block the newer one.
        XCTAssertEqual(sync.request(Size(cols: 50, rows: 20)), Size(cols: 50, rows: 20))
        XCTAssertNil(sync.request(Size(cols: 40, rows: 20)))
        XCTAssertEqual(sync.finished(Size(cols: 50, rows: 20), failure: "busy"), Size(cols: 40, rows: 20))
    }

    func testARefusedResizeSaysTheSizeTheTerminalKept() {
        XCTAssertEqual(terminalResizeMessage("The device didn't respond.", host: Size(cols: 80, rows: 24),
                                             deviceName: "Studio"),
                       "Studio didn't resize this terminal: The device didn't respond. It stays 80×24.")
    }

    // MARK: #439 localhost page typing

    func testALongPasteGoesInPiecesThePageTakes() {
        let paste = String(repeating: "a", count: 2001)
        // Fails on main: one 2,001-character insert, which the computer refuses.
        XCTAssertEqual(LocalhostPages.typingEdits(from: "", to: paste),
                       [.text(String(repeating: "a", count: 2000)), .text("a")])
        XCTAssertEqual(LocalhostPages.typingEdits(from: "Bay", to: "Bay" + paste).count, 2)
        let edits = LocalhostPages.typingEdits(from: "x", to: "y" + paste)
        XCTAssertEqual(edits.first, .key("backspace"))
        XCTAssertEqual(edits.dropFirst().map { if case .text(let t) = $0 { t } else { "" } }.joined(), "y" + paste)
    }

    func testChunksCountScalarsAndKeepCharactersWhole() {
        XCTAssertEqual(LocalhostPages.textChunks(""), [])
        XCTAssertEqual(LocalhostPages.textChunks("abcde", limit: 2), ["ab", "cd", "e"])
        // "é" as e + combining acute is two scalars, one character.
        let combining = "e\u{301}"
        XCTAssertEqual(LocalhostPages.textChunks("a" + combining + "b", limit: 2), ["a", combining, "b"])
        let flags = String(repeating: "🇸🇬", count: 3)  // two scalars each
        let chunks = LocalhostPages.textChunks(flags, limit: 3)
        XCTAssertEqual(chunks, ["🇸🇬", "🇸🇬", "🇸🇬"])
        XCTAssertTrue(chunks.allSatisfy { $0.unicodeScalars.count <= 3 })
        let long = String(repeating: "🙂", count: 4500)
        let pieces = LocalhostPages.textChunks(long)
        XCTAssertEqual(pieces.joined(), long)
        XCTAssertTrue(pieces.allSatisfy { $0.unicodeScalars.count <= LocalhostPages.maxTextChars })
    }

    func testARefusedEditIsSentAgainWithTheNextOne() {
        var typing = LocalhostTyping()
        let first = typing.edits(to: "Bas")
        XCTAssertEqual(first.map(\.input), [.text("Bas")])
        typing.accepted(first[0])
        let second = typing.edits(to: "Basil")
        XCTAssertEqual(second.map(\.input), [.text("il")])
        XCTAssertNil(typing.refused(second[0], dropped: []))
        XCTAssertEqual(typing.confirmed, "Bas")
        // Main assumed "il" arrived and sent only the newest letter.
        XCTAssertEqual(typing.edits(to: "Basils").map(\.input), [.text("ils")])
    }

    func testARefusedReturnPutsTheTextBack() {
        var typing = LocalhostTyping()
        let text = typing.edits(to: "plant")
        let enter = typing.submit(draft: "plant")
        XCTAssertEqual(enter.input, .key("enter"))
        XCTAssertEqual(typing.sent, "")
        XCTAssertEqual(typing.refused(text[0], dropped: [enter]), "plant",
                       "the Enter never went, so the field gets its text back")
        XCTAssertEqual(typing.sent, "")
        XCTAssertEqual(typing.edits(to: "plant").map(\.input), [.text("plant")])
    }

    func testTheInputQueueDropsTypingThatFollowedARefusal() async {
        let queue = LocalhostInputQueue()
        queue.viewId = "page-1"
        var sent: [LocalhostPageInput] = []
        queue.send = { _, event in
            sent.append(event)
            if event == .text("bad") { throw RelayError.rpc("send at most 2000 characters at a time") }
        }
        var accepted: [String] = []
        var refused: (LocalhostTypedEdit, [LocalhostTypedEdit])?
        queue.onTyped = { accepted.append($0.after) }
        queue.onTypingRefused = { edit, dropped, _ in refused = (edit, dropped) }
        queue.enqueue(typed: LocalhostTypedEdit(input: .text("ok"), after: "ok"))
        queue.enqueue(typed: LocalhostTypedEdit(input: .text("bad"), after: "okbad"))
        queue.enqueue(.tap(x: 1, y: 1))
        queue.enqueue(typed: LocalhostTypedEdit(input: .key("enter"), after: "", restore: "okbad"))
        for _ in 0..<50 where refused == nil || sent.count < 3 { await Task.yield() }
        XCTAssertEqual(accepted, ["ok"])
        XCTAssertEqual(refused?.0.input, .text("bad"))
        XCTAssertEqual(refused?.1.map(\.input), [.key("enter")])
        XCTAssertEqual(sent, [.text("ok"), .text("bad"), .tap(x: 1, y: 1)], "no Enter after refused text")
    }

    func testATypingRefusalSaysWhyAndThatTheTextStayed() {
        XCTAssertEqual(LocalhostPages.typingFailure(RelayError.rpc("send at most 2000 characters at a time"),
                                                    deviceName: "Studio"),
                       "The page didn't take your typing: send at most 2000 characters at a time. Your text is still here.")
        XCTAssertEqual(LocalhostPages.typingFailure(RelayError.timeout, deviceName: "Studio"),
                       "Couldn't reach Studio, so your typing didn't arrive: The device didn't respond. Your text is still here.")
    }

    // MARK: #440 simulator shutdown

    func testOnlyAConfirmedShutdownClosesTheViewer() {
        XCTAssertEqual(SimulatorShutdownOutcome(error: nil, deviceName: "Studio"), .stopped)
        XCTAssertEqual(SimulatorShutdownOutcome(error: RelayError.rpc("simctl shutdown failed: busy"), deviceName: "Studio"),
                       .stillRunning("simctl shutdown failed: busy"))
        XCTAssertEqual(SimulatorShutdownOutcome(error: RelayError.timeout, deviceName: "Studio"),
                       .stillRunning("Couldn't reach Studio: The device didn't respond"))
    }

    // MARK: #442 simulator typing

    func testRejectedTextStaysAndReturnSendsNoEnter() {
        var typing = SimulatorTyping()
        XCTAssertEqual(typing.submit("café", enter: true), .text("café"))
        XCTAssertNil(typing.submit("café", enter: true), "one text at a time")
        typing.refused(.text("café"), reason: "Not typed: 'é' can't be typed on a US keyboard")
        XCTAssertNil(typing.sending)
        XCTAssertFalse(typing.enterAfter, "no Enter after a refused text")
        XCTAssertEqual(typing.refusal, "Not typed: 'é' can't be typed on a US keyboard")
        // The field still holds the text; sending again clears the refusal.
        XCTAssertEqual(typing.submit("cafe", enter: true), .text("cafe"))
        XCTAssertNil(typing.refusal)
    }

    func testAcceptedTextClearsTheFieldThenReturnSendsEnter() {
        var typing = SimulatorTyping()
        XCTAssertEqual(typing.submit("hello", enter: true), .text("hello"))
        let after = typing.accepted(.text("hello"), draft: "hello")
        XCTAssertEqual(after.draft, "")
        XCTAssertEqual(after.send, .enter)
        // Send (no Return) sends no Enter, and letters typed while waiting stay.
        XCTAssertEqual(typing.submit("abc", enter: false), .text("abc"))
        let kept = typing.accepted(.text("abc"), draft: "abcde")
        XCTAssertEqual(kept.draft, "de")
        XCTAssertNil(kept.send)
        // An empty field: Return is just Enter, Send is nothing.
        XCTAssertEqual(typing.submit("", enter: true), .enter)
        XCTAssertNil(typing.submit("", enter: false))
    }

    func testTheSimulatorQueueReportsWhatTheMacRefused() async {
        let queue = InputQueue()
        var sent: [SimulatorInput] = []
        queue.send = { event in
            sent.append(event)
            if event == .text("é") { throw RelayError.rpc("'é' can't be typed on a US keyboard") }
        }
        var results: [String] = []
        queue.enqueue(.text("é")) { results.append($0 == nil ? "ok" : "refused") }
        queue.enqueue(.key("backspace")) { results.append($0 == nil ? "ok" : "refused") }
        for _ in 0..<50 where results.count < 2 { await Task.yield() }
        XCTAssertEqual(results, ["refused", "ok"])
        XCTAssertEqual(sent, [.text("é"), .key("backspace")])
        XCTAssertEqual(SimulatorTyping.failure(RelayError.rpc("'é' can't be typed on a US keyboard"), deviceName: "Studio"),
                       "Not typed: 'é' can't be typed on a US keyboard")
    }
}
