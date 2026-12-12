import XCTest
@testable import Harness

@MainActor
final class KeyboardMicTests: XCTestCase {
    func testOnlyRecentReadyHostCanAcceptAMicTap() {
        let suite = "KeyboardMicTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bridge = KeyboardBridge(defaults: defaults)
        bridge.warmHeartbeat = 100
        bridge.state = .warmReady
        XCTAssertTrue(bridge.canStartWarmCapture(now: 106))
        XCTAssertFalse(bridge.canStartWarmCapture(now: 115), "Three missed heartbeats cannot mean ready")
        XCTAssertFalse(bridge.canStartWarmCapture(now: 99))
        for state in [KeyboardDictationState.idle, .recording, .transcribing, .error("Interrupted")] {
            bridge.state = state
            XCTAssertFalse(bridge.canStartWarmCapture(now: 101), "\(state) is not an acknowledgement of this tap")
        }
        bridge.state = .warmReady
        bridge.updateSettings { $0.keepWarmSession = false }
        XCTAssertFalse(bridge.canStartWarmCapture(now: 101))
        bridge.updateSettings { $0.keepWarmSession = true; $0.preferCohereWhenWarm = false }
        XCTAssertFalse(bridge.canStartWarmCapture(now: 101))
    }

    func testOpeningAudioGraphDoesNotMeanRecording() {
        XCTAssertEqual(KeyboardCapturePhase.localStartup(hasAudio: false), .starting)
        XCTAssertEqual(KeyboardCapturePhase.localStartup(hasAudio: true), .recording(viaWarmHost: false))
    }

    func testCancelledStartupWatchdogCannotExpireOnRetry() async {
        let old = Task { await KeyboardCapturePhase.watchdogExpired(after: .seconds(5)) }
        old.cancel()
        let expired = await old.value
        XCTAssertFalse(expired)
        let realTimeout = await KeyboardCapturePhase.watchdogExpired(after: .zero)
        XCTAssertTrue(realTimeout)
    }

    func testHiddenOrSupersededKeyboardDoesNotLosePendingText() {
        let suite = "KeyboardDelivery.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bridge = KeyboardBridge(defaults: defaults)
        let item = KeyboardPendingTranscript(id: "new", text: "Hello", rawText: "Hello", createdAt: 1)
        bridge.publishPendingTranscript(item)
        XCTAssertNil(bridge.takePendingTranscript(id: "new", keyboardVisible: false))
        XCTAssertNil(bridge.takePendingTranscript(id: "old", keyboardVisible: true))
        XCTAssertEqual(bridge.takePendingTranscript(id: "new", keyboardVisible: true), item)
        XCTAssertNil(bridge.peekPendingTranscript())
    }

    func testMissingFinalRetriesFullRecordingBeforeUsingSettledWords() async throws {
        enum Failure: Error { case failed }
        let recovered = try await KeyboardCapturePhase.recognize(settled: "first", primary: { "   " }, retry: { "first and last" })
        XCTAssertEqual(recovered, "first and last")
        let saved = try await KeyboardCapturePhase.recognize(settled: "saved", primary: { throw Failure.failed }, retry: { "" })
        XCTAssertEqual(saved, "saved")
        let complete = try await KeyboardCapturePhase.recognize(settled: "first", primary: { "complete" }, retry: { XCTFail(); return "" })
        XCTAssertEqual(complete, "complete")
        do {
            _ = try await KeyboardCapturePhase.recognize(settled: "saved", primary: { throw CancellationError() }, retry: { XCTFail(); return "" })
            XCTFail("Cancelled dictation must not insert text")
        } catch is CancellationError {}
    }

    func testEmptyRecognitionDoesNotInventWords() async throws {
        let result = try await KeyboardCapturePhase.recognize(settled: "", primary: { "" }, retry: { "  " })
        XCTAssertTrue(result.isEmpty)
    }
}
