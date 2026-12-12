// The phone's runner for the composer's Steer and the closed editor's lease
// (docs/test-plans/ios-composer-steer.md): the `composerDelivery`,
// `composerSteerOutcome` and `leaseRelease` tables in
// apps/parity/vectors/message-queue.json. Their copy is also in ux-contract.json,
// which `testEveryContractStringIsInTheSwiftSource` checks.
// An extension of ParityTests so parity.yml's `-only-testing:HarnessTests/ParityTests` runs it.

import XCTest
@testable import Harness

private let steerRepositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()  // apps/ios
    .deletingLastPathComponent().deletingLastPathComponent()  // repo root

private func messageQueueVector() throws -> [String: Any] {
    let path = "apps/parity/vectors/message-queue.json"
    let data = try Data(contentsOf: steerRepositoryRoot.appendingPathComponent(path))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], path)
}

private func vectorRows(_ object: [String: Any], _ key: String) throws -> [[String: Any]] {
    try XCTUnwrap(object[key] as? [[String: Any]], key)
}

private func optionalText(_ value: Any?) -> String? { value as? String }

extension ParityTests {
    /// CS-P1
    func testComposerDeliveryMatchesTheVector() throws {
        let rows = try vectorRows(try messageQueueVector(), "composerDelivery")
        XCTAssertFalse(rows.isEmpty)
        for c in rows {
            let name = c["name"] as? String ?? "\(c)"
            let expect = try XCTUnwrap(c["expect"] as? [String: Any], name)
            let got = MessageQueue.composerDelivery(
                turnRunning: c["turnRunning"] as! Bool, hasAttachments: c["hasAttachments"] as! Bool,
                hostSupportsActions: c["hostSupportsActions"] as! Bool, hostOnline: c["hostOnline"] as! Bool,
                agentSteers: c["agentSteers"] as! Bool, holdForTurnEnd: c["holdForTurnEnd"] as! Bool)
            XCTAssertEqual(got.action.rawValue, expect["action"] as? String, name)
            XCTAssertEqual(got.steerBlock?.rawValue, optionalText(expect["steerBlock"]), name)
            XCTAssertEqual(got.chipLabel, expect["chipLabel"] as? String, name)
            XCTAssertEqual(got.accessibilityLabel, expect["accessibilityLabel"] as? String, name)
            XCTAssertEqual(got.notice, optionalText(expect["notice"]), name)
        }
    }

    /// CS-P2
    func testComposerSteerOutcomeMatchesTheVector() throws {
        let rows = try vectorRows(try messageQueueVector(), "composerSteerOutcome")
        XCTAssertFalse(rows.isEmpty)
        for c in rows {
            let outcome = MessageQueue.composerSteerOutcome(acknowledged: c["acknowledged"] as? Bool,
                                                            rowStillQueued: c["rowStillQueued"] as! Bool)
            XCTAssertEqual(outcome.rawValue, c["expect"] as? String, "\(c)")
            XCTAssertEqual(MessageQueue.composerSteerNotice(outcome), optionalText(c["notice"]), "\(c)")
        }
    }

    /// LR-P1
    func testLeaseReleaseMatchesTheVector() throws {
        let results: [String: QueueEditFinishResult] = [
            "finished": .finished, "unavailable": .unavailable, "conflict": .conflict,
            "lost": .lost, "missing": .missing,
        ]
        let rows = try vectorRows(try messageQueueVector(), "leaseRelease")
        XCTAssertEqual(Set(rows.compactMap { $0["result"] as? String }), Set(results.keys),
                       "every finish result has a row")
        for c in rows {
            let result = try XCTUnwrap(results[c["result"] as? String ?? ""], "\(c)")
            let got = MessageQueue.leaseRelease(result)
            XCTAssertEqual(got.row.rawValue, c["row"] as? String, "\(c)")
            XCTAssertEqual(got.notice, optionalText(c["notice"]), "\(c)")
            XCTAssertEqual(got.offersRetry, c["offersRetry"] as? Bool, "\(c)")
        }
    }
}
