import XCTest
@testable import Harness

/// A stand-in chat2 edge for `ChatRoomClient`'s HTTPS cycle. Registered for
/// `URLSession.shared` (which the client uses) and only answering one
/// made-up host, so no other test's requests reach it.
final class Chat2HTTPStub: URLProtocol {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Wait this long before answering (a slow POST, say).
        var delay: TimeInterval = 0
        /// Deliver the body in pieces of this size, as a network would.
        var chunkSize = 64 * 1024
        /// End with this error after the body instead of finishing.
        var failure: Error?
    }

    static let host = "chat2-stub.invalid"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var route: ((URLRequest) -> Reply)?
    nonisolated(unsafe) private static var seen: [URLRequest] = []

    static func install(_ route: @escaping (URLRequest) -> Reply) {
        lock.withLock {
            self.route = route
            seen = []
        }
        URLProtocol.registerClass(Chat2HTTPStub.self)
    }

    static func uninstall() {
        URLProtocol.unregisterClass(Chat2HTTPStub.self)
        lock.withLock {
            route = nil
            seen = []
        }
    }

    static var requests: [URLRequest] { lock.withLock { seen } }

    static func url(_ path: String) -> URL {
        URL(string: "https://\(host)\(path)")!
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let reply = Self.lock.withLock { () -> Reply in
            Self.seen.append(request)
            return Self.route?(request) ?? Reply(status: 404)
        }
        let deliver = { [weak self] in
            guard let self, let client = self.client else { return }
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                           httpVersion: "HTTP/1.1", headerFields: reply.headers)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            var off = 0
            while off < reply.body.count {
                let end = min(off + reply.chunkSize, reply.body.count)
                client.urlProtocol(self, didLoad: reply.body.subdata(in: off..<end))
                off = end
            }
            if let failure = reply.failure {
                // The connection drops a moment after the bytes it carried.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                    client.urlProtocol(self, didFailWithError: failure)
                }
            } else {
                client.urlProtocolDidFinishLoading(self)
            }
        }
        if reply.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay, execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {}
}

/// The app's doc + cursor, reduced to what `ChatRoomClient` asks of it. The
/// cursor rules follow `SessionStore`'s delegate.
@MainActor
final class FakeChatDoc {
    var cursor: UInt64
    var verified: Bool
    /// Whether the doc holds the room checkpoint's frontier.
    var containsCheckpoint = false
    var checkpoints: [UInt64] = []
    /// Row seqs imported, in order (each row's payload is its seq).
    var rows: [UInt64] = []
    var retired: [String] = []

    init(cursor: UInt64, verified: Bool) {
        self.cursor = cursor
        self.verified = verified
    }

    nonisolated static func seq(_ payload: Data) -> UInt64 {
        UInt64(String(decoding: payload, as: UTF8.self)) ?? .max
    }

    var delegate: ChatRoomClient.Delegate {
        ChatRoomClient.Delegate(
            cursor: { self.cursor },
            containsFrontier: { _ in self.containsCheckpoint },
            applyCheckpoint: { _, seq in
                self.containsCheckpoint = true
                self.checkpoints.append(seq)
                self.cursor = max(self.cursor, seq)
                return true
            },
            applyRow: { payload, seq in
                self.rows.append(Self.seq(payload))
                self.cursor = max(self.cursor, seq)
            },
            applyRows: { payloads, seq in
                self.rows += payloads.map(Self.seq)
                self.cursor = max(self.cursor, seq)
            },
            advanceCursor: { seq in self.cursor = max(self.cursor, seq) },
            clampCursor: { seq in
                guard self.cursor > seq else { return }
                self.cursor = seq
                self.verified = false
            },
            setCursor: { seq in
                if seq < self.cursor { self.verified = false }
                self.cursor = seq
            },
            cursorVerified: { self.verified },
            setCursorVerified: { self.verified = $0 },
            retirePush: { self.retired.append($0) },
            event: { _ in })
    }
}

/// A made-up room log: what the edge's `/rows?after=` answers.
struct FakeRoom {
    var headSeq: UInt64
    var checkpointSeq: UInt64 = 0
    var checkpointSize: UInt64 = 0

    /// The `/rows?after=` body: u32-LE length-prefixed frames, state first,
    /// then every row above `after`, then ROWS_DONE.
    func rowsBody(after: UInt64) -> Data {
        var frames = [ChatWire.encode(ChatFrameType.state, header: [
            "headSeq": headSeq, "seqFloor": 0, "checkpointSeq": checkpointSeq,
            "checkpointSize": checkpointSize, "rowCount": headSeq, "rowBytes": headSeq,
        ], payload: Data("frontier".utf8))]
        if after < headSeq {
            for seq in (after + 1)...headSeq {
                frames.append(ChatWire.encode(ChatFrameType.row, header: ["seq": seq],
                                              payload: Data(String(seq).utf8)))
            }
        }
        frames.append(ChatWire.encode(ChatFrameType.rowsDone, header: [:]))
        var body = Data()
        for frame in frames {
            var len = UInt32(frame.count).littleEndian
            withUnsafeBytes(of: &len) { body.append(contentsOf: $0) }
            body.append(frame)
        }
        return body
    }
}

func afterParam(_ request: URLRequest) -> UInt64? {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
        .queryItems?.first { $0.name == "after" }?.value.flatMap(UInt64.init)
}

func batchParam(_ request: URLRequest) -> String? {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
        .queryItems?.first { $0.name == "batchId" }?.value
}

/// #278: the HTTPS sync cycle (`ChatRoomClient.pullSync`), the transport on
/// networks that block WebSockets. Synthetic rooms and rows only.
final class ChatRoomPullSyncTests: XCTestCase {
    override func tearDown() {
        Chat2HTTPStub.uninstall()
        super.tearDown()
    }

    /// The edge answers rows from `room`, the checkpoint from `checkpoint`,
    /// and pushes with an ack after `pushDelay`.
    private func serve(_ room: FakeRoom, checkpoint: Data = Data(), pushDelay: TimeInterval = 0,
                       pushStatus: Int = 200) {
        Chat2HTTPStub.install { request in
            let path = request.url!.path
            if path.hasSuffix("/checkpoint") {
                return .init(headers: ["x-chat2-checkpoint-seq": String(room.checkpointSeq)],
                             body: checkpoint)
            }
            if request.httpMethod == "POST" {
                return .init(status: pushStatus, body: Data(#"{"seq":1}"#.utf8), delay: pushDelay)
            }
            return .init(body: room.rowsBody(after: afterParam(request) ?? 0))
        }
    }

    private func client(_ doc: FakeChatDoc) async -> ChatRoomClient {
        ChatRoomClient(
            chatId: "chat-test", device: "device-test",
            urlProvider: { nil },
            checkpointRequest: { URLRequest(url: Chat2HTTPStub.url("/chat2/chat-test/checkpoint")) },
            rowsRequest: { URLRequest(url: Chat2HTTPStub.url("/chat2/chat-test/rows?after=\($0)")) },
            pushRequest: { id in
                var request = URLRequest(url: Chat2HTTPStub.url("/chat2/chat-test/rows?batchId=\(id)"))
                request.httpMethod = "POST"
                return request
            },
            delegate: await doc.delegate)
    }

    private var pulls: [UInt64] {
        Chat2HTTPStub.requests.filter { $0.httpMethod != "POST" && !$0.url!.path.hasSuffix("/checkpoint") }
            .compactMap(afterParam)
    }

    /// The room was reset to 5 rows while this device's verified cursor sat
    /// at 50. One cycle must lower the cursor and fetch rows 1...5; before
    /// the fix every poll asked for rows after 50 and got none, forever.
    @MainActor
    func testAResetRoomIsRefetchedFromTheStart() async {
        serve(FakeRoom(headSeq: 5))
        let doc = FakeChatDoc(cursor: 50, verified: true)
        let room = await client(doc)
        await room.pullSync()
        XCTAssertEqual(doc.rows, [1, 2, 3, 4, 5], "the reset room's rows were not fetched")
        XCTAssertEqual(doc.cursor, 5)
        XCTAssertEqual(pulls, [50, 0])
        // The next poll asks from the honest cursor.
        await room.pullSync()
        XCTAssertEqual(pulls.last, 5)
        XCTAssertEqual(doc.rows, [1, 2, 3, 4, 5])
    }

    /// The reset room has a checkpoint (seq 3) the doc lacks: import it, set
    /// the cursor to it, then fetch the rows above it.
    @MainActor
    func testAResetRoomWithACheckpointCatchesUpPastIt() async {
        serve(FakeRoom(headSeq: 5, checkpointSeq: 3, checkpointSize: 16),
              checkpoint: Data(repeating: 7, count: 16))
        let doc = FakeChatDoc(cursor: 50, verified: true)
        let room = await client(doc)
        await room.pullSync()
        XCTAssertEqual(doc.checkpoints, [3])
        XCTAssertEqual(doc.rows, [4, 5], "rows above the checkpoint were not fetched")
        XCTAssertEqual(doc.cursor, 5)
        XCTAssertEqual(pulls, [50, 3])
    }

    /// Rows fetched from an old cursor (2) that the imported checkpoint (10)
    /// already covers are not imported again; only 11 and 12 are new.
    @MainActor
    func testRowsTheCheckpointCoversAreNotReapplied() async {
        serve(FakeRoom(headSeq: 12, checkpointSeq: 10, checkpointSize: 16),
              checkpoint: Data(repeating: 7, count: 16))
        let doc = FakeChatDoc(cursor: 2, verified: true)
        let room = await client(doc)
        await room.pullSync()
        XCTAssertEqual(doc.checkpoints, [10])
        XCTAssertEqual(doc.rows, [11, 12], "rows fetched before the checkpoint were replayed")
        XCTAssertEqual(doc.cursor, 12)
        XCTAssertEqual(pulls, [2], "no refetch is needed when the cursor moves up")
    }

    /// Two HTTPS cycles overlap (the start-up pull and the poll, or the pull
    /// and the socket's push pass): a queued batch is POSTed once, by the
    /// cycle that claimed it.
    @MainActor
    func testOverlappingCyclesPushABatchOnce() async {
        serve(FakeRoom(headSeq: 0), pushDelay: 0.3)
        let doc = FakeChatDoc(cursor: 0, verified: true)
        let room = await client(doc)
        await room.enqueue(batchId: "batch-a", update: Data("edit".utf8))
        async let first: Void = room.pullSync()
        async let second: Void = room.pullSync()
        _ = await (first, second)
        let posts = Chat2HTTPStub.requests.filter { $0.httpMethod == "POST" }.compactMap(batchParam)
        XCTAssertEqual(posts, ["batch-a"], "the batch was pushed more than once")
        XCTAssertEqual(doc.retired, ["batch-a"])
    }

    /// A push that fails is released, so the next cycle sends it again.
    @MainActor
    func testAFailedPushIsRetriedByTheNextCycle() async {
        serve(FakeRoom(headSeq: 0), pushStatus: 503)
        let doc = FakeChatDoc(cursor: 0, verified: true)
        let room = await client(doc)
        await room.enqueue(batchId: "batch-b", update: Data("edit".utf8))
        await room.pullSync()
        await room.pullSync()
        let posts = Chat2HTTPStub.requests.filter { $0.httpMethod == "POST" }.compactMap(batchParam)
        XCTAssertEqual(posts, ["batch-b", "batch-b"])
        XCTAssertEqual(doc.retired, [])
    }
}
