import XCTest
@testable import Harness

/// The Attachments editor's confirm control (#434) and preview states (#437).
final class QueuedImageEditorRulesTests: XCTestCase {
    // MARK: #434 Save waits for picked photos

    func testSaveIsDisabledWhileAPickedPhotoLoads() {
        // Removing one image then picking a replacement: the draft already
        // differs and could be saved, but the replacement isn't in it yet.
        let loading = QueuedEditorConfirm.resolve(changed: true, canConfirm: true, saving: false, loadingPhotos: 1)
        XCTAssertEqual(loading, QueuedEditorConfirm(action: .save, enabled: false))
        let loaded = QueuedEditorConfirm.resolve(changed: true, canConfirm: true, saving: false, loadingPhotos: 0)
        XCTAssertEqual(loaded, QueuedEditorConfirm(action: .save, enabled: true))
    }

    func testCloseAlsoWaitsSoAPickIsNotDroppedSilently() {
        let state = QueuedEditorConfirm.resolve(changed: false, canConfirm: false, saving: false, loadingPhotos: 2)
        XCTAssertEqual(state, QueuedEditorConfirm(action: .close, enabled: false))
        XCTAssertEqual(QueuedEditorConfirm.resolve(changed: false, canConfirm: false, saving: false, loadingPhotos: 0),
                       QueuedEditorConfirm(action: .close, enabled: true))
    }

    func testExistingRulesHold() {
        XCTAssertFalse(QueuedEditorConfirm.resolve(changed: true, canConfirm: true, saving: true, loadingPhotos: 0).enabled,
                       "no second save while one runs")
        XCTAssertFalse(QueuedEditorConfirm.resolve(changed: true, canConfirm: false, saving: false, loadingPhotos: 0).enabled,
                       "a message with nothing left can't be saved")
    }

    func testLoadingLineSaysWhatIsHappening() {
        XCTAssertNil(QueuedEditorConfirm.loadingLine(0))
        XCTAssertEqual(QueuedEditorConfirm.loadingLine(1), "Adding the photo…")
        XCTAssertEqual(QueuedEditorConfirm.loadingLine(3), "Adding 3 photos…")
    }

    // MARK: #437 A failed preview offers Retry

    private let path = "uploads/one.png"

    func testAFailedReadShowsFailedNotASpinner() {
        var tracker = QueuedPreviewTracker()
        XCTAssertEqual(tracker.phase(path, read: .loading), .loading)
        tracker.observe(path, read: .error)
        XCTAssertEqual(tracker.phase(path, read: .error), .failed)
    }

    func testFailureSticksAfterTheCacheBackOffEnds() {
        // After its back-off the cache reports a failed read as loading,
        // although nothing is loading. That must not bring the spinner back.
        var tracker = QueuedPreviewTracker()
        tracker.observe(path, read: .error)
        tracker.observe(path, read: .loading)
        XCTAssertEqual(tracker.phase(path, read: .loading), .failed)
    }

    func testRetryWaitsOutTheBackOffThenFollowsTheAttempt() {
        var tracker = QueuedPreviewTracker()
        tracker.observe(path, read: .error)
        tracker.retry(path)
        XCTAssertEqual(tracker.phase(path, read: .error), .loading, "a retry shows progress at once")
        tracker.observe(path, read: .error)  // the cache declined: still in back-off
        XCTAssertTrue(tracker.isWaiting(path))
        XCTAssertEqual(tracker.phase(path, read: .error), .loading)
        tracker.observe(path, read: .loading)  // the cache started the read
        XCTAssertFalse(tracker.isWaiting(path))
        XCTAssertTrue(tracker.isRetrying(path))
        tracker.observe(path, read: .loaded)
        XCTAssertEqual(tracker.phase(path, read: .loaded), .loaded)
        XCTAssertFalse(tracker.isRetrying(path))
    }

    func testARetryThatFailsOffersRetryAgain() {
        var tracker = QueuedPreviewTracker()
        tracker.observe(path, read: .error)
        tracker.retry(path)
        tracker.observe(path, read: .loading)
        tracker.observe(path, read: .error)
        XCTAssertEqual(tracker.phase(path, read: .error), .failed)
        XCTAssertFalse(tracker.isRetrying(path))
    }

    func testARetryThatNeverSettlesFailsAgainInsteadOfSpinning() {
        var tracker = QueuedPreviewTracker()
        tracker.observe(path, read: .error)
        tracker.retry(path)
        tracker.observe(path, read: .loading)
        tracker.giveUp(path)
        XCTAssertEqual(tracker.phase(path, read: .loading), .failed)
        // A late success still shows.
        tracker.observe(path, read: .loaded)
        XCTAssertEqual(tracker.phase(path, read: .loaded), .loaded)
    }

    func testGivingUpWithoutARetryChangesNothing() {
        var tracker = QueuedPreviewTracker()
        tracker.giveUp(path)
        XCTAssertEqual(tracker.phase(path, read: .loading), .loading)
    }

    func testFailureLineCountsFailedPreviewsAndKeepsTheImage() {
        var tracker = QueuedPreviewTracker()
        let other = "uploads/two.png"
        tracker.observe(path, read: .error)
        let reads: [String: QueuedPreviewRead] = [path: .loading, other: .loaded]
        XCTAssertEqual(tracker.failedCount([path, other]) { reads[$0]! }, 1)
        XCTAssertNil(QueuedPreviewTracker.failureLine(0))
        XCTAssertEqual(QueuedPreviewTracker.failureLine(1),
                       "Couldn't load the preview from your computer. Tap to retry.")
        XCTAssertEqual(QueuedPreviewTracker.failureLine(2),
                       "Couldn't load 2 previews from your computer. Tap to retry.")
    }
}
