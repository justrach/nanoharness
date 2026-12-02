import XCTest
@testable import Harness

/// #278: the rules `ChatRoomClient` pulled out of its transports, and the
/// cost of reading a checkpoint body.
final class ChatRoomClientRulesTests: XCTestCase {
    private typealias Push = ChatRoomClient.PendingPush

    private func queue(_ ids: String...) -> [Push] {
        ids.map { Push(batchId: $0, bytes: Data($0.utf8)) }
    }

    // MARK: One in-flight rule for both transports

    func testABatchTheSocketHasInFlightIsNotPushedOverHTTP() {
        var pending = queue("a", "b")
        XCTAssertEqual(ChatRoomClient.claimPushes(&pending, for: .socket).map(\.batchId), ["a", "b"])
        XCTAssertEqual(ChatRoomClient.claimPushes(&pending, for: .http).map(\.batchId), [])
        pending.append(contentsOf: queue("c"))
        XCTAssertEqual(ChatRoomClient.claimPushes(&pending, for: .http).map(\.batchId), ["c"])
    }

    func testABatchAnHTTPCycleHasInFlightIsNotPushedOnTheSocket() {
        var pending = queue("a")
        XCTAssertEqual(ChatRoomClient.claimPushes(&pending, for: .http).map(\.batchId), ["a"])
        XCTAssertEqual(ChatRoomClient.claimPushes(&pending, for: .socket).map(\.batchId), [])
        // A redial releases the socket's claims only.
        ChatRoomClient.releasePushes(&pending, for: .socket)
        XCTAssertEqual(ChatRoomClient.claimPushes(&pending, for: .socket).map(\.batchId), [])
        // The HTTP cycle ending hands it back.
        ChatRoomClient.releasePushes(&pending, for: .http, batchIds: ["a"])
        XCTAssertEqual(ChatRoomClient.claimPushes(&pending, for: .socket).map(\.batchId), ["a"])
    }

    func testReleasingNamedBatchesLeavesTheLanesOtherClaims() {
        var pending = queue("a", "b")
        _ = ChatRoomClient.claimPushes(&pending, for: .http)
        ChatRoomClient.releasePushes(&pending, for: .http, batchIds: ["b"])
        XCTAssertEqual(pending.map(\.claim), [.http, nil])
    }

    // MARK: Which rows an HTTPS pull applies

    func testPullRowsRefetchesOnlyWhenThePlanMovesTheCursorDown() {
        // Room reset (cursor 50, head 5) or amnesty: fetch again from the plan.
        XCTAssertEqual(ChatRoomClient.pullRows(fetchedAfter: 50, planAfter: 0), .refetch(after: 0))
        XCTAssertEqual(ChatRoomClient.pullRows(fetchedAfter: 50, planAfter: 3), .refetch(after: 3))
        // Steady state: the fetched rows are the plan's rows.
        XCTAssertEqual(ChatRoomClient.pullRows(fetchedAfter: 7, planAfter: 7), .apply(after: 7))
        // A checkpoint moved it up: keep only the rows above the checkpoint.
        XCTAssertEqual(ChatRoomClient.pullRows(fetchedAfter: 2, planAfter: 10), .apply(after: 10))
    }

    /// The shared catch-up plan still reads a cursor above the head as fresh
    /// (pinned by protocol/chat2-vectors.json); pullSync acts on it.
    func testTheCatchUpPlanStillTreatsACursorAboveTheHeadAsFresh() throws {
        let state = try XCTUnwrap(ChatStateHeader(["headSeq": 5]))
        XCTAssertEqual(chatPlanCatchUp(cursor: 50, state: state, frontierContained: true),
                       .rowsOnly(after: 0))
    }

    // MARK: Reading a checkpoint body (shape test)

    /// The checkpoint body was read one byte per async step; it is now read
    /// in the chunks the network delivers. Same bytes, and on a synthetic
    /// 8 MiB body the chunked read is at least 4x faster (measured far more;
    /// the ratio is generous so a loaded machine still passes).
    func testACheckpointBodyIsReadInChunksNotBytes() async throws {
        let body = Data((0..<(8 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        Chat2HTTPStub.install { _ in .init(body: body) }
        defer { Chat2HTTPStub.uninstall() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Chat2HTTPStub.self]
        let session = URLSession(configuration: config)
        let request = URLRequest(url: Chat2HTTPStub.url("/chat2/chat-test/checkpoint"))
        let clock = ContinuousClock()

        // Before: `for try await byte in stream { got.append(byte) }`.
        var byByte = Data()
        let byteTime = try await clock.measure {
            let (bytes, _) = try await session.bytes(for: request)
            for try await byte in bytes {
                byByte.append(byte)
            }
        }
        // After: what fetchCheckpoint reads now.
        var byChunk = Data()
        var chunks = 0
        let chunkTime = try await clock.measure {
            let (stream, response) = try await ChatRoomClient.bodyChunks(for: request, session: session)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            for try await chunk in stream {
                byChunk.append(chunk)
                chunks += 1
            }
        }
        XCTAssertEqual(byByte, body)
        XCTAssertEqual(byChunk, body)
        XCTAssertLessThan(chunks, body.count / 1024, "the body was not delivered in chunks")
        let ratio = byteTime / chunkTime
        print("checkpoint read: by byte \(byteTime), by chunk \(chunkTime), ratio \(ratio)")
        XCTAssertGreaterThanOrEqual(ratio, 4, "by byte \(byteTime), by chunk \(chunkTime)")
    }

    /// A body that stops partway (64 KiB in) throws after the bytes it
    /// delivered, so fetchCheckpoint keeps them and resumes with a Range
    /// request.
    func testABodyThatDropsMidwayThrowsAfterItsBytes() async throws {
        Chat2HTTPStub.install { _ in
            .init(headers: ["Content-Type": "application/octet-stream"],
                  body: Data(repeating: 1, count: 64 * 1024), failure: URLError(.networkConnectionLost))
        }
        defer { Chat2HTTPStub.uninstall() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Chat2HTTPStub.self]
        let session = URLSession(configuration: config)
        let request = URLRequest(url: Chat2HTTPStub.url("/chat2/chat-test/checkpoint"))
        let (stream, _) = try await ChatRoomClient.bodyChunks(for: request, session: session)
        var got = Data()
        do {
            for try await chunk in stream { got.append(chunk) }
            XCTFail("a dropped body finished as if complete")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
        }
        XCTAssertEqual(got, Data(repeating: 1, count: 64 * 1024))
    }
}
