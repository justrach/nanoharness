// The composer's steer for a row it has just written can reach the host before
// the row does: the row travels in the chat room, the steer over the relay, and
// the host answers `sent: false` for a row it hasn't seen (#432).
// Plan: docs/test-plans/ios-composer-steer.md, rows CS-18 and CS-19.

import Loro
import XCTest
@testable import Harness

@MainActor
final class ComposerSteerRaceTests: XCTestCase {
    private func store() -> SessionStore {
        SessionStore(chatId: "chat-1", config: AppConfig(
            edgeURL: URL(string: "https://example.test")!,
            mode: .dev, userId: "u1", orgId: "o1",
            deviceId: "ios-test", deviceName: "Test iPhone",
            devBearer: "cmt_dev_test"))
    }

    /// CS-18: the host hadn't seen the row at the first ask, and takes it at the second.
    func testASteerThatBeatsItsRowToTheHostIsAskedAgain() async throws {
        let store = store()
        let id = try XCTUnwrap(store.enqueueMessage(text: "Use the shorter example", holdForTurnEnd: false))
        var methods: [String] = []
        let outcome = await store.steerJustQueuedRow(id: id, retryDelays: [.zero, .zero]) { method, _ in
            methods.append(method)
            return QueueActionReply(sent: methods.count >= 2)
        }
        XCTAssertEqual(outcome, .steered)
        XCTAssertEqual(methods, ["SteerQueuedMessageNow", "SteerQueuedMessageNow"],
                       "asks again, and only ever steers: never SendQueuedMessageNow")
        XCTAssertNil(store.queueActionError)
    }

    /// CS-19: it stops asking once its tries are spent, or once the row has
    /// left this phone's queue, and then reads the host's answer as before.
    func testItStopsAskingWhenTheTriesRunOutOrTheRowLeaves() async throws {
        let store = store()
        let id = try XCTUnwrap(store.enqueueMessage(text: "Use the shorter example", holdForTurnEnd: false))
        var calls = 0
        let refused = await store.steerJustQueuedRow(id: id, retryDelays: [.zero, .zero]) { _, _ in
            calls += 1
            return QueueActionReply(sent: false)
        }
        XCTAssertEqual(refused, .keptQueued)
        XCTAssertEqual(calls, 3, "one ask and two retries")
        XCTAssertEqual(store.queue.map(\.id), [id])
        XCTAssertEqual(store.queueActionError,
                       "The host didn’t take the steer. Your message is queued for when the turn ends.")

        calls = 0
        let delivered = await store.steerJustQueuedRow(id: id, retryDelays: [.zero, .zero]) { _, _ in
            calls += 1
            // The host's drain sent it as the next turn; its projection arrives.
            try store.doc.getMovableList(id: "queue").delete(pos: 0, len: 1)
            store.doc.commit()
            store.refreshQueue()
            return QueueActionReply(sent: false)
        }
        XCTAssertEqual(delivered, .delivered)
        XCTAssertEqual(calls, 1, "a row that left the queue is not asked about again")
        XCTAssertNil(store.queueActionError)
    }

    /// CS-20: an error ends the asking at once (the agent can't steer, or the
    /// host is unreachable); retrying is only for a row the host hasn't seen.
    func testAnErrorIsNotRetried() async throws {
        let store = store()
        let id = try XCTUnwrap(store.enqueueMessage(text: "Use the shorter example", holdForTurnEnd: false))
        var calls = 0
        let outcome = await store.steerJustQueuedRow(id: id, retryDelays: [.zero, .zero]) { _, _ in
            calls += 1
            throw RelayError.rpc("the selected agent cannot accept mid-turn steering")
        }
        XCTAssertEqual(outcome, .keptQueued)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(store.queueActionsPending.isEmpty)
    }
}
