import Loro
import XCTest
@testable import Harness

@MainActor
final class StopOutcomeTests: XCTestCase {
    private func makeStore() -> SessionStore {
        let config = AppConfig(edgeURL: URL(string: "http://localhost:1")!, mode: .dev,
                               userId: "u", orgId: "o", deviceId: "phone",
                               deviceName: "phone", tokens: nil, devBearer: "u@o")
        let store = SessionStore(chatId: "stop-outcome-\(UUID())", config: config, offline: true)
        store.attachView()
        return store
    }

    private func command(_ index: UInt32, in store: SessionStore) throws -> LoroMap {
        try XCTUnwrap(store.doc.getList(id: "commands").get(index: index)?.asLoroMap())
    }

    private func settle(_ command: LoroMap, as status: String, in store: SessionStore) throws {
        try command.insert(key: "status", v: status)
        try command.insert(key: "resolution", v: "internal host resolution / secret path")
        store.doc.commit()
        store.project()
    }

    private func awaitProjection(_ store: SessionStore) async throws {
        for _ in 0..<200 {
            if !store.docIsBusy { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Projection or deferred write did not finish")
    }

    func testOnlyConfirmedStopFailuresHaveUserFacingCopy() async throws {
        let states: [(status: String, message: String?)] = [
            ("pending", nil),
            ("unknown-future-status", nil),
            ("applied", nil),
            ("rejected", "The host couldn’t stop the response."),
            ("superseded", "Stop was skipped: the response ended or a newer Stop took priority."),
            ("expired", "Stop expired before it could take effect."),
        ]
        for (status, message) in states {
            let store = makeStore()
            store.sendInterrupt()
            let stop = try command(0, in: store)
            XCTAssertEqual(stop.get(key: "kind")?.asValue()?.stringValue, "interrupt")
            XCTAssertEqual(stop.get(key: "status")?.asValue()?.stringValue, "pending")
            XCTAssertNil(store.stopFailure)
            try settle(stop, as: status, in: store)
            try await awaitProjection(store)
            XCTAssertEqual(store.stopFailure, message, "projected outcome: \(status)")
            XCTAssertEqual(store.doc.getList(id: "commands").len(), 1, "never retry a Stop")
            if message != nil {
                store.sendInterrupt()
                XCTAssertNil(store.stopFailure, "a new tap clears the earlier failure immediately")
            }
        }
    }

    func testOlderStopReplyInFlightCannotSpeakForTheLatestTap() async throws {
        let store = makeStore()
        store.sendInterrupt()
        let earlier = try command(0, in: store)
        try settle(earlier, as: "rejected", in: store)
        XCTAssertTrue(store.docIsBusy, "the earlier projection is still in flight")
        store.sendInterrupt()
        XCTAssertNil(store.stopFailure)
        try await awaitProjection(store)
        let latest = try command(1, in: store)
        XCTAssertEqual(latest.get(key: "status")?.asValue()?.stringValue, "pending")
        XCTAssertNil(store.stopFailure, "the earlier projection must not restore its failure")

        let other = try store.doc.getList(id: "commands").pushContainer(child: LoroMap())
        try other.insert(key: "id", v: "other-stop")
        try other.insert(key: "kind", v: "interrupt")
        try other.insert(key: "issuedBy", v: "other-device")
        try settle(other, as: "superseded", in: store)
        let historical = try store.doc.getList(id: "commands").pushContainer(child: LoroMap())
        try historical.insert(key: "id", v: "historical-stop")
        try historical.insert(key: "kind", v: "interrupt")
        try historical.insert(key: "issuedBy", v: "phone")
        try settle(historical, as: "expired", in: store)
        try await awaitProjection(store)
        XCTAssertNil(store.stopFailure, "other ledger entries don't describe the latest tap")

        try settle(latest, as: "expired", in: store)
        try await awaitProjection(store)
        XCTAssertEqual(store.stopFailure, "Stop expired before it could take effect.")
    }
}
