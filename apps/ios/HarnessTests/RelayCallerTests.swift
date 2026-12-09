// #418, #421, #422: the phone names itself on every relayed request, so a
// computer can tell which device sent a gated call (an upload commit, a
// terminal, a branch switch, a worktree, a queued command) and approve it,
// instead of refusing it as unidentified. Plan:
// docs/test-plans/ios-relay-caller-id.md. The shared rule's vector runs in
// ParityTests.testTheRelayCallerRuleMatches.
//
// The relay tests talk to `FakeRelayHost`, a loopback WebSocket stand-in for
// the edge's device room and the computer behind it: it records each
// ControlRpc request frame exactly as the phone sent it and answers it. No
// traffic leaves the simulator; every id, path and name is synthetic.

import Network
import XCTest
@testable import Harness

private let phone = "phone-synthetic"
private let mac = "mac-synthetic"
private let unidentified = "This action wasn't run: Studio Mac couldn't tell which device sent it, so it "
    + "can't be approved. Update CodeGraff on this device, then try again."

/// A loopback device room with a host behind it. `answer` returns the reply
/// body for one request (`["ok": ...]`, `["err": ...]`, `["done": true]`);
/// the id is added for it.
final class FakeRelayHost: @unchecked Sendable {
    struct Request {
        let method: String
        /// The frame's `params`, as JSON decoded it (`nil` if absent).
        let params: Any?
        var object: [String: Any]? { params as? [String: Any] }
    }

    typealias Answer = @Sendable (_ method: String, _ params: Any?) -> [String: Any]

    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-relay-host")
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var connections: [NWConnection] = []
    private let answer: Answer
    /// Methods whose first request the room answers with a relay
    /// `host_offline` frame instead of passing it on, as a dropped host leg
    /// does: the phone tears the link down and retries.
    private var offlineOnce: Set<String>

    init(offlineOnce: Set<String> = [],
         answer: @escaping Answer = { _, _ in ["ok": [String: Any]()] }) throws {
        self.offlineOnce = offlineOnce
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        let parameters = NWParameters.tcp
        // Bound to loopback, so nothing off this machine can reach it.
        // (`acceptLocalOnly` resets every connection in the simulator.)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        listener = try NWListener(using: parameters, on: .any)
        self.answer = answer
    }

    /// Starts listening; the edge URL a test `AppConfig` points at.
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = NSLock()
            var resumed = false
            func resume(_ result: Result<Void, Error>) {
                once.lock()
                defer { once.unlock() }
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: resume(.success(()))
                case .failed(let error): resume(.failure(error))
                case .cancelled: resume(.failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
        let port = try XCTUnwrap(listener.port?.rawValue)
        return try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    /// Every request frame so far, in arrival order. A request is recorded
    /// before it is answered, so once a call returns its frame is here.
    var requests: [Request] { lock.withLock { recorded } }

    func requests(_ method: String) -> [Request] { requests.filter { $0.method == method } }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let data,
               let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata,
               metadata.opcode == .binary {
                self.handle(data, on: connection)
            }
            if error == nil { self.receive(on: connection) }
        }
    }

    private func handle(_ data: Data, on connection: NWConnection) {
        guard let decoded = DeviceRelayClient.decodeFrame(data),
              decoded.0.k == DeviceRelayClient.rpcKind,
              let text = String(data: decoded.1, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            // A cancel frame has no method; it is not a request.
            guard let frame = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = (frame["id"] as? NSNumber)?.uint64Value,
                  let method = frame["method"] as? String else { continue }
            let params = frame["params"]
            let dropped = lock.withLock {
                recorded.append(Request(method: method, params: params))
                return offlineOnce.remove(method) != nil
            }
            if dropped {
                let out = DeviceRelayClient.encodeFrame(
                    header: #"{"s":" relay","k":" relay"}"#, payload: Data(#"{"error":"host_offline"}"#.utf8))
                let context = NWConnection.ContentContext(
                    identifier: "relay", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
                connection.send(content: out, contentContext: context, isComplete: true, completion: .idempotent)
                continue
            }
            var reply = answer(method, params)
            reply["id"] = id
            guard let body = try? JSONSerialization.data(withJSONObject: reply) else { continue }
            let out = DeviceRelayClient.encodeFrame(header: #"{"s":"rpc","k":"rpc"}"#, payload: body)
            let context = NWConnection.ContentContext(
                identifier: "rpc", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
            connection.send(content: out, contentContext: context, isComplete: true, completion: .idempotent)
        }
    }
}

private struct AnyReply: Decodable {}

final class RelayCallerTests: XCTestCase {
    private var host: FakeRelayHost?

    override func tearDown() {
        host?.stop()
        host = nil
        super.tearDown()
    }

    private func config(edge: URL, deviceId: String = phone) -> AppConfig {
        AppConfig(edgeURL: edge, mode: .dev, userId: "user-synthetic", orgId: "org-synthetic",
                  deviceId: deviceId, deviceName: "Synthetic Phone", devBearer: "token-synthetic")
    }

    private func startHost(offlineOnce: Set<String> = [],
                           answer: @escaping FakeRelayHost.Answer = { _, _ in ["ok": [String: Any]()] })
        async throws -> URL {
        let host = try FakeRelayHost(offlineOnce: offlineOnce, answer: answer)
        self.host = host
        return try await host.start()
    }

    /// Each first-action method the phone sends a computer, with synthetic
    /// params shaped as its call site sends them.
    private let gatedCalls: [(String, [String: Any])] = [
        ("UploadCommit", ["uploadId": "upload-synthetic", "fileName": "synthetic.png"]),
        ("OpenTerminal", OpenTerminalParams(chatId: "chat-synthetic", cols: 80, rows: 24,
                                            cwd: "/synthetic/repo").toDictionary()),
        ("WriteTerminal", WriteTerminalParams(terminalId: "term-synthetic", data: "bHMK").toDictionary()),
        ("ResizeTerminal", ResizeTerminalParams(terminalId: "term-synthetic", cols: 100, rows: 30).toDictionary()),
        ("CloseTerminal", CloseTerminalParams(terminalId: "term-synthetic").toDictionary()),
        ("SwitchRef", ["repoPath": "/synthetic/repo", "refName": "feature/synthetic"]),
        ("CreateWorktree", ["repoPath": "/synthetic/repo", "branch": "main", "spaceId": "space-synthetic"]),
        ("QueueCommand", ["chatId": "chat-synthetic",
                          "command": ["kind": "dismissInput", "requestId": "req-synthetic"]]),
        // The phone's side-chat create names the host as payload `deviceId`.
        ("Mutate", ["op": "createChat", "chatId": "chat-synthetic", "deviceId": mac]),
    ]

    private func assertNamesThePhone(_ request: FakeRelayHost.Request, sent: [String: Any],
                                     file: StaticString = #filePath, line: UInt = #line) {
        let params = request.object ?? [:]
        XCTAssertEqual(params[RelayCaller.param] as? String, phone,
                       "\(request.method) must name this phone", file: file, line: line)
        var rest = params
        rest.removeValue(forKey: RelayCaller.param)
        XCTAssertEqual(NSDictionary(dictionary: rest), NSDictionary(dictionary: sent),
                       "\(request.method)'s own params go unchanged", file: file, line: line)
    }

    // MARK: The rule (pure)

    /// RC-ID-1. Fails on the base: the stub stamps nothing.
    func testTheRuleNamesThisPhoneOnAPlainCall() {
        let stamped = RelayCaller.stamp(["repoPath": "/synthetic/repo", "refName": "main"], deviceId: phone)
        XCTAssertEqual(stamped[RelayCaller.param] as? String, phone)
        XCTAssertEqual(stamped["repoPath"] as? String, "/synthetic/repo")
        XCTAssertEqual(stamped["refName"] as? String, "main")
        XCTAssertEqual(stamped.count, 3)
    }

    /// RC-ID-4. Fails on the base: the stub stamps nothing, so the host would
    /// read the payload's `deviceId` (the Mac) as the caller.
    func testThePayloadDeviceIdNeverStandsInForThePhone() {
        let stamped = RelayCaller.stamp(["op": "createChat", "deviceId": mac], deviceId: phone)
        XCTAssertEqual(stamped[RelayCaller.param] as? String, phone)
        XCTAssertEqual(stamped["deviceId"] as? String, mac, "payload is never changed")
    }

    /// RC-ID-5, guard: a call that already names a device keeps it.
    func testTheRuleKeepsACallThatAlreadyNamesADevice() {
        let gate = RemoteControlGate.params(phoneDeviceId: phone)
        XCTAssertEqual(NSDictionary(dictionary: RelayCaller.stamp(gate, deviceId: phone)),
                       NSDictionary(dictionary: gate))
        let other: [String: Any] = [RelayCaller.param: "tablet-synthetic"]
        XCTAssertEqual(RelayCaller.stamp(other, deviceId: phone)[RelayCaller.param] as? String,
                       "tablet-synthetic")
    }

    /// RC-ID-6. Fails on the base: an empty, blank or placeholder caller is
    /// sent as it is and the host refuses the call.
    func testTheRuleReplacesACallerTheHostCouldNotIdentify() {
        for bad in ["", "  ", "\n", RelayCaller.unknownCaller] {
            let stamped = RelayCaller.stamp([RelayCaller.param: bad], deviceId: phone)
            XCTAssertEqual(stamped[RelayCaller.param] as? String, phone, "\(bad.debugDescription)")
        }
        let null = RelayCaller.stamp([RelayCaller.param: NSNull()], deviceId: phone)
        XCTAssertEqual(null[RelayCaller.param] as? String, phone)
    }

    /// RC-ID-7, guard: with no usable id of its own the phone stamps nothing,
    /// never an empty or blank caller, and never borrows a payload id.
    func testTheRuleStampsNothingWithoutAUsableId() {
        for own in ["", "   ", "\t", RelayCaller.unknownCaller] {
            let stamped = RelayCaller.stamp(["deviceId": mac, "refName": "main"], deviceId: own)
            XCTAssertNil(stamped[RelayCaller.param], "\(own.debugDescription)")
            XCTAssertEqual(stamped.count, 2)
        }
    }

    /// RC-ID-8, guard: params that are not an object go as they are.
    func testNonObjectParamsGoAsTheyAre() {
        XCTAssertTrue(RelayCaller.stamp(json: NSNull(), deviceId: phone) is NSNull)
        XCTAssertEqual(RelayCaller.stamp(json: ["synthetic", 1] as [Any], deviceId: phone) as? NSArray,
                       ["synthetic", 1] as NSArray)
        XCTAssertEqual(RelayCaller.stamp(json: "synthetic", deviceId: phone) as? String, "synthetic")
    }

    /// RC-ID-9, guard: the key is the one `GetRemoteControl` already names
    /// the phone with, and the one the host reads first.
    func testTheCallerKeyIsTheRemoteControlGatesKey() {
        XCTAssertEqual(RelayCaller.param, "relayDeviceId")
        XCTAssertEqual(RelayCaller.param, RemoteControlGate.callerParam)
        XCTAssertEqual(RelayCaller.unknownCaller, "unknown")
    }

    // MARK: Every call and stream (DeviceRelayClient over a loopback relay)

    /// RC-ID-2: every gated call names this phone, never the host the client
    /// dials, and its own params go unchanged. Fails on the base: no frame
    /// carries `relayDeviceId`.
    func testEveryGatedCallNamesThisPhone() async throws {
        let edge = try await startHost()
        let client = DeviceRelayClient(deviceId: mac, config: config(edge: edge))
        for (method, params) in gatedCalls {
            let _: AnyReply = try await client.call(method: method, params: params, retry: false)
        }
        await client.close()
        let requests = try XCTUnwrap(host).requests
        XCTAssertEqual(requests.map { $0.method }, gatedCalls.map { $0.0 })
        for (request, (_, sent)) in zip(requests, gatedCalls) {
            assertNamesThePhone(request, sent: sent)
            XCTAssertNotEqual(request.object?[RelayCaller.param] as? String, mac,
                              "\(request.method) must not name the host it dials")
        }
    }

    /// RC-ID-3: a stream names this phone too. Fails on the base.
    func testAStreamNamesThisPhone() async throws {
        let edge = try await startHost { _, _ in ["done": true] }
        let client = DeviceRelayClient(deviceId: mac, config: config(edge: edge))
        let sent = SubscribeTerminalParams(terminalId: "term-synthetic", afterSeq: 4).toDictionary()
        let stream: AsyncThrowingStream<AnyReply, Error> = try await client.stream(
            method: "SubscribeTerminal", params: sent)
        for try await _ in stream {}
        await client.close()
        let request = try XCTUnwrap(try XCTUnwrap(host).requests("SubscribeTerminal").first)
        assertNamesThePhone(request, sent: sent)
    }

    /// RC-ID-5 end to end, guard: the remote-control check already names the
    /// phone and goes out with exactly that one key.
    func testTheRemoteControlCheckStillNamesOnlyThisPhone() async throws {
        let edge = try await startHost { _, _ in ["ok": ["enabled": true]] }
        let client = DeviceRelayClient(deviceId: mac, config: config(edge: edge))
        let _: AnyReply = try await client.call(method: RemoteControlGate.method,
                                                params: RemoteControlGate.params(phoneDeviceId: phone))
        await client.close()
        let request = try XCTUnwrap(try XCTUnwrap(host).requests(RemoteControlGate.method).first)
        XCTAssertEqual(NSDictionary(dictionary: request.object ?? [:]),
                       NSDictionary(dictionary: [RelayCaller.param: phone]))
    }

    /// RC-ID-7 end to end, guard: a phone without a usable id sends no
    /// caller at all, so the host refuses it as unidentified rather than
    /// reading a blank id as a device.
    func testAPhoneWithoutAUsableIdSendsNoCaller() async throws {
        let edge = try await startHost()
        for own in ["", "   "] {
            let client = DeviceRelayClient(deviceId: mac, config: config(edge: edge, deviceId: own))
            let _: AnyReply = try await client.call(method: "SwitchRef",
                                                    params: ["repoPath": "/synthetic/repo", "refName": "main"])
            await client.close()
        }
        let requests = try XCTUnwrap(host).requests("SwitchRef")
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertNil(request.object?[RelayCaller.param])
        }
    }

    /// RC-ID-23 (breaker): a call retried after the host leg drops, and a
    /// stream opened on the link that replaced it, still name this phone:
    /// the stamp is made per attempt, not once per call site.
    func testARetriedCallAndAStreamAfterAReconnectNameThisPhone() async throws {
        let edge = try await startHost(offlineOnce: ["SwitchRef", "SubscribeTerminal"]) { method, _ in
            method == "SubscribeTerminal" ? ["done": true] : ["ok": ["branch": "main"]]
        }
        let client = DeviceRelayClient(deviceId: mac, config: config(edge: edge))
        let sent: [String: Any] = ["repoPath": "/synthetic/repo", "refName": "main"]
        let _: AnyReply = try await client.call(method: "SwitchRef", params: sent)
        let switches = try XCTUnwrap(host).requests("SwitchRef")
        XCTAssertEqual(switches.count, 2, "the first attempt was dropped and retried")
        for request in switches { assertNamesThePhone(request, sent: sent) }

        // The first stream dies with the link; the view opens it again.
        let resume = SubscribeTerminalParams(terminalId: "term-synthetic", afterSeq: 9).toDictionary()
        for _ in 0..<2 {
            do {
                let stream: AsyncThrowingStream<AnyReply, Error> = try await client.stream(
                    method: "SubscribeTerminal", params: resume)
                for try await _ in stream {}
            } catch {}
        }
        await client.close()
        let subscribes = try XCTUnwrap(host).requests("SubscribeTerminal")
        XCTAssertEqual(subscribes.count, 2, "dropped once, then opened again")
        for request in subscribes { assertNamesThePhone(request, sent: resume) }
    }

    // MARK: The user-facing paths

    /// RC-ID-14 (#418): an image upload's chunks and commit name this phone.
    /// Fails on the base: the commit names nobody, which the host refuses.
    func testAnImageUploadNamesThisPhoneOnEveryChunkAndTheCommit() async throws {
        let edge = try await startHost { method, _ in
            method == "UploadCommit" ? ["ok": ["path": "/synthetic/uploads/synthetic.png"]] : ["ok": ["ok": true]]
        }
        let client = DeviceRelayClient(deviceId: mac, config: config(edge: edge))
        let path = try await uploadAttachmentChunked(relay: client, name: "synthetic.png",
                                                     data: Data(repeating: 0x5A, count: 64),
                                                     uploadId: "upload-synthetic")
        await client.close()
        XCTAssertEqual(path, "/synthetic/uploads/synthetic.png")
        let requests = try XCTUnwrap(host).requests
        XCTAssertFalse(try XCTUnwrap(host).requests("UploadChunk").isEmpty)
        XCTAssertEqual(try XCTUnwrap(host).requests("UploadCommit").count, 1)
        for request in requests {
            XCTAssertEqual(request.object?[RelayCaller.param] as? String, phone, request.method)
        }
    }

    /// RC-ID-15, guard: a refused commit reaches the caller with the host's
    /// words, so the send can say why it failed.
    func testARefusedUploadCommitThrowsTheHostsWords() async throws {
        let edge = try await startHost { method, _ in
            method == "UploadCommit" ? ["err": unidentified] : ["ok": ["ok": true]]
        }
        let client = DeviceRelayClient(deviceId: mac, config: config(edge: edge))
        do {
            _ = try await uploadAttachmentChunked(relay: client, name: "synthetic.png",
                                                  data: Data(repeating: 0x5A, count: 8),
                                                  uploadId: "upload-synthetic")
            XCTFail("a refused commit must throw")
        } catch {
            XCTAssertEqual(describeUserFacingError(error), unidentified)
        }
        await client.close()
    }

    /// RC-ID-16 (#422): a branch switch from the store names this phone.
    /// Fails on the base.
    @MainActor
    func testSwitchingABranchNamesThisPhone() async throws {
        let edge = try await startHost { _, _ in ["ok": ["branch": "feature/synthetic"]] }
        let store = WorkspaceStore(config: config(edge: edge))
        let error = await store.switchRef(deviceId: mac, repoPath: "/synthetic/repo", refName: "feature/synthetic")
        await store.relay(for: mac).close()
        XCTAssertNil(error)
        let request = try XCTUnwrap(try XCTUnwrap(host).requests("SwitchRef").first)
        assertNamesThePhone(request, sent: ["repoPath": "/synthetic/repo", "refName": "feature/synthetic"])
    }

    /// RC-ID-17, guard: a refused branch switch says why, in the host's words.
    @MainActor
    func testARefusedBranchSwitchSaysWhy() async throws {
        let edge = try await startHost { _, _ in ["err": unidentified] }
        let store = WorkspaceStore(config: config(edge: edge))
        let error = await store.switchRef(deviceId: mac, repoPath: "/synthetic/repo", refName: "main")
        await store.relay(for: mac).close()
        XCTAssertEqual(error, unidentified)
    }

    /// RC-ID-18 (#422): a worktree from the store names this phone, and a
    /// created one returns its path. Fails on the base: no caller.
    @MainActor
    func testCreatingAWorktreeNamesThisPhoneAndReturnsItsPath() async throws {
        let edge = try await startHost { _, _ in ["ok": ["path": "/synthetic/worktrees/one"]] }
        let store = WorkspaceStore(config: config(edge: edge))
        let outcome = await store.createWorktree(deviceId: mac, spaceId: "space-synthetic",
                                                 repoPath: "/synthetic/repo", branch: "main")
        await store.relay(for: mac).close()
        XCTAssertEqual(outcome, .created(path: "/synthetic/worktrees/one"))
        let request = try XCTUnwrap(try XCTUnwrap(host).requests("CreateWorktree").first)
        assertNamesThePhone(request, sent: ["repoPath": "/synthetic/repo", "branch": "main",
                                            "spaceId": "space-synthetic"])
    }

    /// RC-ID-19 (#422): a refused worktree says why, in the host's words,
    /// instead of vanishing. Fails on the base: `try?` swallows it.
    @MainActor
    func testARefusedWorktreeSaysWhy() async throws {
        let edge = try await startHost { _, _ in ["err": unidentified] }
        let store = WorkspaceStore(config: config(edge: edge))
        let outcome = await store.createWorktree(deviceId: mac, spaceId: "space-synthetic",
                                                 repoPath: "/synthetic/repo", branch: "main")
        await store.relay(for: mac).close()
        XCTAssertEqual(outcome, .refused(unidentified))
    }

    /// RC-ID-20: a worktree the host can't be reached for says so, not "".
    /// Fails on the base: `try?` swallows it.
    @MainActor
    func testAnUnreachableWorktreeSaysWhy() async throws {
        let edge = try await startHost()
        host?.stop()
        let store = WorkspaceStore(config: config(edge: edge))
        let outcome = await store.createWorktree(deviceId: mac, spaceId: "space-synthetic",
                                                 repoPath: "/synthetic/repo", branch: "main")
        await store.relay(for: mac).close()
        guard case .refused(let why) = outcome else {
            return XCTFail("an unreachable host is not a worktree: \(outcome)")
        }
        XCTAssertFalse(why.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "the person is told why")
    }
}
