// Closing the queued Attachments editor gives its lease back, and says when the
// host didn't confirm it (#438). Plan: docs/test-plans/ios-composer-steer.md
// (LR rows). The result table also lives in apps/parity/vectors/message-queue.json
// (`leaseRelease`) and runs in ParityTests+ComposerSteer.swift.

import XCTest
@testable import Harness

final class QueueLeaseReleaseTests: XCTestCase {
    private let unconfirmed = "The chat host didn’t confirm it let the queued message go. Retry, or it will need review before it sends."
    private let refused = "The chat host didn’t release the queued message. Retry, or review it in the queue."
    private let lost = "Edit protection changed on the chat host. Check the message in the queue."
    private let gone = "That queued message is no longer available."

    private let lease = QueueEditLease(rowId: "row-b", leaseId: "lease-1", text: "Then review keyboard navigation.",
                                       baseTextHash: "hash", expiresAtMs: 60_000)

    private func row(_ id: String, gate: QueueDeliveryGate?) -> QueuedMessage {
        var item = QueuedMessage(id: id, text: "Then review keyboard navigation.")
        item.deliveryGate = gate
        return item
    }

    // MARK: The host's answer (rule)

    /// LR-1 (guard)
    func testAConfirmedReleaseFreesTheRowQuietly() {
        XCTAssertEqual(MessageQueue.leaseRelease(.finished),
                       QueueLeaseReleaseOutcome(row: .released, notice: nil, offersRetry: false))
    }

    /// LR-2
    func testAnUnreachableHostLeavesTheRowHeldSaysSoAndOffersRetry() {
        XCTAssertEqual(MessageQueue.leaseRelease(.unavailable),
                       QueueLeaseReleaseOutcome(row: .held, notice: unconfirmed, offersRetry: true))
    }

    /// LR-3
    func testARefusedReleaseLeavesTheRowHeldSaysSoAndOffersRetry() {
        XCTAssertEqual(MessageQueue.leaseRelease(.conflict),
                       QueueLeaseReleaseOutcome(row: .held, notice: refused, offersRetry: true))
    }

    /// LR-4
    func testALostLeaseLeavesTheRowToTheHostWithoutRetry() {
        XCTAssertEqual(MessageQueue.leaseRelease(.lost),
                       QueueLeaseReleaseOutcome(row: .hostDecides, notice: lost, offersRetry: false))
    }

    /// LR-5
    func testAMissingRowIsGoneWithoutRetry() {
        XCTAssertEqual(MessageQueue.leaseRelease(.missing),
                       QueueLeaseReleaseOutcome(row: .gone, notice: gone, offersRetry: false))
    }

    // MARK: The kept lease (state)

    /// LR-6: unreachable, retried while still unreachable, then retried and confirmed.
    func testARetriedReleaseKeepsItsLeaseUntilTheHostConfirms() {
        var state = QueueLeaseReleaseState()
        state.record(.unavailable, releasing: lease)
        XCTAssertEqual(state.lease, lease, "the lease is kept so the release can be retried")
        XCTAssertEqual(state.notice, unconfirmed)
        XCTAssertTrue(state.offersRetry)
        XCTAssertTrue(state.releaseUnconfirmed(for: "row-b"))
        XCTAssertFalse(state.releaseUnconfirmed(for: "row-a"))

        state.record(.unavailable, releasing: lease)
        XCTAssertEqual(state.lease, lease)
        XCTAssertTrue(state.offersRetry)

        state.record(.finished, releasing: lease)
        XCTAssertNil(state.lease)
        XCTAssertNil(state.notice)
        XCTAssertFalse(state.offersRetry)
        XCTAssertFalse(state.releaseUnconfirmed(for: "row-b"))
    }

    /// LR-7: a refused release stays retryable; a lost lease is let go.
    func testARefusedReleaseIsRetryableAndALostOneIsNot() {
        var state = QueueLeaseReleaseState()
        state.record(.conflict, releasing: lease)
        XCTAssertEqual(state.lease, lease)
        XCTAssertEqual(state.notice, refused)
        state.record(.lost, releasing: lease)
        XCTAssertNil(state.lease)
        XCTAssertEqual(state.notice, lost)
        XCTAssertFalse(state.offersRetry)
    }

    /// LR-8: reopening the editor after a failed release uses the lease this
    /// phone still holds; the host would refuse a new one as "locked".
    func testTheEditorReopensOnTheLeaseItCouldNotRelease() {
        var state = QueueLeaseReleaseState()
        XCTAssertNil(state.lease(toReopen: "row-b"), "nothing held: begin a new edit")
        state.record(.unavailable, releasing: lease)
        XCTAssertEqual(state.lease(toReopen: "row-b"), lease)
        XCTAssertNil(state.lease(toReopen: "row-a"), "another row begins its own edit")
        state.record(.finished, releasing: lease)
        XCTAssertNil(state.lease(toReopen: "row-b"))
        state.record(.unavailable, releasing: lease)
        state.record(.lost, releasing: lease)
        XCTAssertNil(state.lease(toReopen: "row-b"), "a lost lease is not reused")
    }

    /// LR-9: the kept lease follows the host's projection of the row.
    func testTheKeptLeaseFollowsTheHostsProjection() {
        func reconciled(_ queue: [QueuedMessage]) -> QueueLeaseReleaseState {
            var state = QueueLeaseReleaseState()
            state.record(.unavailable, releasing: lease)
            state.reconcile(with: queue, ownDeviceId: "ios-test")
            return state
        }
        let stillEditing = reconciled([row("row-b", gate: .editing(ownerDeviceId: "ios-test", expiresAtMs: 60_000))])
        XCTAssertEqual(stillEditing.lease, lease, "the host still holds the row for this phone")
        XCTAssertEqual(stillEditing.notice, unconfirmed)

        // Expired into review: the host still accepts a cancel naming this lease,
        // which clears the review, so Retry stays useful.
        let review = reconciled([row("row-b", gate: .reviewRequired(ownerDeviceId: "ios-test"))])
        XCTAssertEqual(review.lease, lease)
        XCTAssertTrue(review.offersRetry)

        let free = reconciled([row("row-b", gate: nil)])
        XCTAssertNil(free.lease, "the release landed; only its reply was lost")
        XCTAssertNil(free.notice)

        let removed = reconciled([row("row-a", gate: nil)])
        XCTAssertNil(removed.lease)
        XCTAssertNil(removed.notice)

        let otherDevice = reconciled([row("row-b", gate: .editing(ownerDeviceId: "mac", expiresAtMs: 120_000))])
        XCTAssertNil(otherDevice.lease, "another device holds it now; this lease is spent")
        XCTAssertNil(otherDevice.notice)
    }

    /// LR-10: what the row says matches what the host holds.
    func testTheRowSaysWhatTheHostHolds() {
        let editing = row("row-b", gate: .editing(ownerDeviceId: "ios-test", expiresAtMs: 60_000))
        XCTAssertEqual(MessageQueue.rowStatus(editing, editingHere: false, pending: false, releaseUnconfirmed: true),
                       "Release not confirmed")
        XCTAssertEqual(MessageQueue.rowStatus(editing, editingHere: false, pending: false, releaseUnconfirmed: false),
                       "Editing on ios-test")
        XCTAssertEqual(MessageQueue.rowStatus(editing, editingHere: true, pending: false, releaseUnconfirmed: false),
                       "Editing below")
        XCTAssertEqual(MessageQueue.rowStatus(editing, editingHere: false, pending: true, releaseUnconfirmed: true),
                       "Updating…")
        let review = row("row-b", gate: .reviewRequired(ownerDeviceId: "ios-test"))
        XCTAssertEqual(MessageQueue.rowStatus(review, editingHere: false, pending: false, releaseUnconfirmed: true),
                       "Needs review")
        let free = row("row-b", gate: nil)
        XCTAssertNil(MessageQueue.rowStatus(free, editingHere: false, pending: false, releaseUnconfirmed: true),
                     "a free row shows its text, whatever the phone last heard")
    }
}
