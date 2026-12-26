// #459's legacy caller-label checks and VDC-15's protected request checks.
// The stand-in records actual binary RPC frames, with no socket or credentials.
import CryptoKit
import XCTest
@testable import Harness

private let phone = "fixture-phone"
private let hostId = "fixture-host"
private let account = "fixture-account"
private let seed = Data(0..<32)
private let challengeMethod = "DirectControlChallengeV1"
private let actionMethod = "DirectControlCallV1"
private let offerMethod = "DirectControlOfferV1"
private let consentRefusal = "On Field Notes Linux, approve this action in Settings → Devices."

private final class FakeRelayHost: @unchecked Sendable {
    struct Request {
        let method: String
        let params: [String: Any]
    }

    typealias Answer = @Sendable (_ method: String) -> [[String: Any]]
    typealias Challenge = @Sendable (_ purpose: String, _ ordinal: Int) -> [String: Any]

    private let lock = NSLock()
    private var recorded: [Request] = []
    private var offlineOnce: Set<String>
    private let challenge: Challenge
    private let answer: Answer

    init(offlineOnce: Set<String> = [], challenge: @escaping Challenge = FakeRelayHost.challenge,
         answer: @escaping Answer = { _ in [["ok": [:]]] }) {
        self.offlineOnce = offlineOnce
        self.challenge = challenge
        self.answer = answer
    }

    static func challenge(purpose: String, ordinal: Int) -> [String: Any] {
        ["ok": ["accountId": account, "hostId": hostId, "nonce": "fixture-\(ordinal)",
                "pairingId": purpose == "pair" ? "fixture-invitation" : ""]]
    }

    var requests: [Request] { lock.withLock { recorded } }

    func receive(_ frame: Data) throws -> Data? {
        let (header, payload) = try XCTUnwrap(DeviceRelayClient.decodeFrame(frame))
        guard header.k == "rpc" else { return nil }
        let rpc = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        guard let method = rpc["method"] as? String else { return nil } // cancellation
        let params = try XCTUnwrap(rpc["params"] as? [String: Any])
        let id = try XCTUnwrap(rpc["id"] as? NSNumber)
        let logicalMethod = method == actionMethod ? params["method"] as? String ?? method : method
        let (ordinal, drop) = lock.withLock {
            recorded.append(Request(method: method, params: params))
            return (recorded.count, offlineOnce.remove(logicalMethod) != nil)
        }
        if drop {
            return DeviceRelayClient.encodeFrame(header: #"{"s":" relay","k":" relay"}"#,
                                                 payload: Data(#"{"error":"host_offline"}"#.utf8))
        }
        let replies = method == challengeMethod
            ? [challenge(params["purpose"] as? String ?? "", ordinal)] : answer(logicalMethod)
        var response = Data()
        for var reply in replies {
            reply["id"] = id
            response.append(try JSONSerialization.data(withJSONObject: reply))
            response.append(0x0A)
        }
        return DeviceRelayClient.encodeFrame(header: #"{"s":"rpc","k":"rpc"}"#, payload: response)
    }
}

private actor FakeRelaySocket: DeviceRelaySocket {
    typealias Message = URLSessionWebSocketTask.Message
    private let host: FakeRelayHost
    private var queue: [Message] = []
    private var waiter: CheckedContinuation<Message, Error>?
    private var closed = false

    init(_ host: FakeRelayHost) { self.host = host }
    nonisolated func resume() {}
    nonisolated func closeRelaySocket() { Task { await close() } }

    func send(_ message: Message) async throws {
        guard !closed else { throw RelayError.notConnected }
        guard case .data(let data) = message, let bytes = try host.receive(data) else { return }
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: .data(bytes))
        } else {
            queue.append(.data(bytes))
        }
    }

    func receive() async throws -> Message {
        guard !closed else { throw RelayError.notConnected }
        if !queue.isEmpty { return queue.removeFirst() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    private func close() {
        closed = true
        waiter?.resume(throwing: RelayError.notConnected)
        waiter = nil
    }
}

private struct AnyReply: Decodable {}
private struct IntegerReply: Decodable { let value: Int }

final class RelayCallerTests: XCTestCase {
    private let fixtureKeys = DirectControlKeys(load: { _ in seed }, add: { _, _ in
        XCTFail("the fixture key already exists")
        return false
    })

    private func config(deviceId: String = phone) -> AppConfig {
        AppConfig(edgeURL: URL(string: "https://relay.invalid")!, mode: .dev, userId: account,
                  orgId: "fixture-different-org", deviceId: deviceId, deviceName: "Fixture Phone",
                  devBearer: "fixture-token")
    }

    private func relay(_ host: FakeRelayHost, deviceId: String = phone,
                       keys: DirectControlKeys? = nil) -> DeviceRelayClient {
        DeviceRelayClient(deviceId: hostId, config: config(deviceId: deviceId),
                          directControlKeys: keys ?? fixtureKeys, makeSocket: { _ in FakeRelaySocket(host) })
    }

    @MainActor
    private func workspace(_ host: FakeRelayHost) -> WorkspaceStore {
        let keys = fixtureKeys
        return WorkspaceStore(config: config()) { target, config, liveness in
            DeviceRelayClient(deviceId: target, config: config, liveness: liveness,
                              directControlKeys: keys, makeSocket: { _ in FakeRelaySocket(host) })
        }
    }

    @discardableResult
    private func assertProof(_ request: FakeRelayHost.Request, outer: String = actionMethod,
                             method: String, body: [String: Any], nonce: String,
                             purpose: DirectControlV1.Purpose = .action,
                             file: StaticString = #filePath, line: UInt = #line) throws -> DirectControlV1.Envelope {
        let envelope = try JSONDecoder().decode(DirectControlV1.Envelope.self,
                                                 from: JSONSerialization.data(withJSONObject: request.params))
        XCTAssertEqual(request.method, outer, file: file, line: line)
        XCTAssertEqual(request.params.count, 10, "no unsigned params or extra caller label", file: file, line: line)
        XCTAssertEqual(envelope.accountId, account, file: file, line: line)
        XCTAssertEqual(envelope.hostId, hostId, file: file, line: line)
        XCTAssertEqual(envelope.deviceId, phone, file: file, line: line)
        XCTAssertEqual(envelope.method, method, file: file, line: line)
        XCTAssertEqual(envelope.nonce, nonce, file: file, line: line)
        XCTAssertEqual(envelope.pairingId, purpose == .pair ? "fixture-invitation" : "", file: file, line: line)
        XCTAssertNotNil(UUID(uuidString: envelope.operationId), file: file, line: line)
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey
        XCTAssertEqual(envelope.publicKey, key.rawRepresentation.base64EncodedString(), file: file, line: line)
        let signedBody = try XCTUnwrap(Data(base64Encoded: envelope.body))
        XCTAssertEqual(signedBody, try JSONSerialization.data(withJSONObject: body,
                                                               options: [.sortedKeys, .withoutEscapingSlashes]),
                       file: file, line: line)
        let proof = try XCTUnwrap(Data(base64Encoded: envelope.signature))
        XCTAssertTrue(key.isValidSignature(proof, for: try envelope.signingMessage(purpose: purpose, body: signedBody)),
                      file: file, line: line)
        return envelope
    }

    // MARK: Legacy labeling rule (#459)

    func testTheRuleNamesThisPhoneOnAPlainCall() {
        let stamped = RelayCaller.stamp(["repoPath": "/synthetic/repo", "refName": "main"], deviceId: phone)
        XCTAssertEqual(stamped[RelayCaller.param] as? String, phone)
        XCTAssertEqual(stamped["repoPath"] as? String, "/synthetic/repo")
        XCTAssertEqual(stamped["refName"] as? String, "main")
        XCTAssertEqual(stamped.count, 3)
    }

    func testThePayloadDeviceIdNeverStandsInForThePhone() {
        let stamped = RelayCaller.stamp(["op": "createChat", "deviceId": hostId], deviceId: phone)
        XCTAssertEqual(stamped[RelayCaller.param] as? String, phone)
        XCTAssertEqual(stamped["deviceId"] as? String, hostId)
    }

    func testTheRuleKeepsACallThatAlreadyNamesADevice() {
        let gate = RemoteControlGate.params(phoneDeviceId: phone)
        XCTAssertEqual(NSDictionary(dictionary: RelayCaller.stamp(gate, deviceId: phone)),
                       NSDictionary(dictionary: gate))
        let other: [String: Any] = [RelayCaller.param: "tablet-synthetic"]
        XCTAssertEqual(RelayCaller.stamp(other, deviceId: phone)[RelayCaller.param] as? String, "tablet-synthetic")
    }

    func testTheRuleReplacesACallerTheHostCouldNotIdentify() {
        for bad in ["", "  ", "\n", RelayCaller.unknownCaller] {
            let stamped = RelayCaller.stamp([RelayCaller.param: bad], deviceId: phone)
            XCTAssertEqual(stamped[RelayCaller.param] as? String, phone, "\(bad.debugDescription)")
        }
        let null = RelayCaller.stamp([RelayCaller.param: NSNull()], deviceId: phone)
        XCTAssertEqual(null[RelayCaller.param] as? String, phone)
    }

    func testTheRuleStampsNothingWithoutAUsableId() {
        for own in ["", "   ", "\t", RelayCaller.unknownCaller] {
            let stamped = RelayCaller.stamp(["deviceId": hostId, "refName": "main"], deviceId: own)
            XCTAssertNil(stamped[RelayCaller.param], "\(own.debugDescription)")
            XCTAssertEqual(stamped.count, 2)
        }
    }

    func testNonObjectParamsGoAsTheyAre() {
        XCTAssertTrue(RelayCaller.stamp(json: NSNull(), deviceId: phone) is NSNull)
        XCTAssertEqual(RelayCaller.stamp(json: ["synthetic", 1] as [Any], deviceId: phone) as? NSArray,
                       ["synthetic", 1] as NSArray)
        XCTAssertEqual(RelayCaller.stamp(json: "synthetic", deviceId: phone) as? String, "synthetic")
    }

    func testTheCallerKeyIsTheRemoteControlGatesKey() {
        XCTAssertEqual(RelayCaller.param, "relayDeviceId")
        XCTAssertEqual(RelayCaller.param, RemoteControlGate.callerParam)
        XCTAssertEqual(RelayCaller.unknownCaller, "unknown")
    }

    func testLegacyCallsAndStreamsStillUseThePhoneLabel() async throws {
        let host = FakeRelayHost(offlineOnce: ["ListFolders"]) { method in
            method == "WatchWorkspaceFiles" ? [["done": true]] : [["ok": [:]]]
        }
        let client = relay(host)
        let _: AnyReply = try await client.call(method: "ListFolders", params: ["path": "/fixture"])
        let _: AnyReply = try await client.call(method: "Mutate", params: ["deviceId": hostId, "op": "createChat"])
        let _: AnyReply = try await client.call(method: RemoteControlGate.method,
                                                params: RemoteControlGate.params(phoneDeviceId: phone))
        let stream: AsyncThrowingStream<AnyReply, Error> = try await client.stream(method: "WatchWorkspaceFiles", params: [:])
        for try await _ in stream {}
        await client.close()
        XCTAssertEqual(host.requests.map(\.method), ["ListFolders", "ListFolders", "Mutate", "GetRemoteControl", "WatchWorkspaceFiles"])
        for request in host.requests { XCTAssertEqual(request.params[RelayCaller.param] as? String, phone) }
        XCTAssertEqual(host.requests.first { $0.method == "Mutate" }?.params["deviceId"] as? String, hostId)
        XCTAssertEqual(host.requests.first { $0.method == "GetRemoteControl" }?.params.count, 1)
    }

    func testAPhoneWithoutAUsableIdSendsNoLegacyLabel() async throws {
        let host = FakeRelayHost()
        for own in ["", "   "] {
            let client = relay(host, deviceId: own)
            let _: AnyReply = try await client.call(method: "ListFolders", params: [:])
            await client.close()
        }
        XCTAssertEqual(host.requests.count, 2)
        for request in host.requests { XCTAssertNil(request.params[RelayCaller.param]) }
    }

    // MARK: VDC-15: production entry points, signed frames

    func testEveryFirstActionUsesAFreshPhoneProof() async throws {
        // Explicit names from relay_first_action_method; do not derive the
        // expected coverage from the client's own predicate.
        let methods = ["QueueCommand", "RelayCommand", "OpenTerminal", "SubscribeTerminal", "WriteTerminal",
                       "ResizeTerminal", "CloseTerminal", "WriteWorkspaceFile", "AddRepo", "CloneRepo", "CreateRepo",
                       "FetchAll", "SwitchRef", "CreateWorktree", "DeleteWorktree", "GraffWorktreeAction",
                       "UpsertProjectAction", "DeleteProjectAction", "RunProjectAction", "MergeChangeRequest",
                       "McpServerAction", "InvokeNativeExtension", "BotAction", "RunBot", "UploadCommit",
                       "ApplyCheckoutGitAction", "DiscardWorkingTree", "DiscardWorkingTreeFile"]
        let host = FakeRelayHost()
        let client = relay(host)
        // A payload ID belongs to the action, not the signing context.
        let params: [String: Any] = ["deviceId": "untrusted-payload-id", "path": "/fixture/e\u{301} ✨", "index": 5]
        for method in methods { let _: AnyReply = try await client.call(method: method, params: params) }
        await client.close()
        let requests = host.requests
        XCTAssertEqual(requests.map(\.method), methods.flatMap { _ in [challengeMethod, actionMethod] })
        guard requests.count == 2 * methods.count else { return }
        var operations = Set<String>()
        for (index, method) in methods.enumerated() {
            let ordinal = 2 * index + 1
            XCTAssertEqual(requests[ordinal - 1].params as? [String: String], ["purpose": "action"])
            let envelope = try assertProof(requests[ordinal], method: method, body: params, nonce: "fixture-\(ordinal)")
            XCTAssertTrue(operations.insert(envelope.operationId).inserted)
        }
    }

    func testProtectedStreamPreservesItemsAndTheHostRefusal() async throws {
        let host = FakeRelayHost { method in
            method == "SubscribeTerminal" ? [["item": ["value": 7]], ["err": consentRefusal]] : [["ok": [:]]]
        }
        let client = relay(host)
        let params = SubscribeTerminalParams(terminalId: "fixture-terminal", afterSeq: 4).toDictionary()
        let stream: AsyncThrowingStream<IntegerReply, Error> = try await client.stream(method: "SubscribeTerminal", params: params)
        var items: [Int] = []
        do {
            for try await value in stream { items.append(value.value) }
            XCTFail("expected the stream refusal")
        } catch {
            XCTAssertEqual(describeUserFacingError(error), consentRefusal)
        }
        await client.close()
        XCTAssertEqual(items, [7])
        XCTAssertEqual(host.requests.map(\.method), [challengeMethod, actionMethod])
        try assertProof(XCTUnwrap(host.requests.last), method: "SubscribeTerminal", body: params, nonce: "fixture-1")
    }

    func testAnAmbiguousProtectedCallIsNotResent() async throws {
        let host = FakeRelayHost(offlineOnce: ["SwitchRef"])
        let client = relay(host)
        let params = ["repoPath": "/fixture/repo", "refName": "main"]
        do {
            let _: AnyReply = try await client.call(method: "SwitchRef", params: params, retry: true)
            XCTFail("missing acknowledgement should not report success")
        } catch {
            XCTAssertEqual(error as? DirectControlError, .actionUnconfirmed)
        }
        await client.close()
        XCTAssertEqual(host.requests.map(\.method), [challengeMethod, actionMethod])
        try assertProof(XCTUnwrap(host.requests.last), method: "SwitchRef", body: params, nonce: "fixture-1")
    }

    func testLegacyAndWrongIdentityChallengesNeverSendTheAction() async throws {
        let challenges: [(FakeRelayHost.Challenge, DirectControlError)] = [
            ({ _, _ in ["err": "unknown method: DirectControlChallengeV1"] }, .unsupportedHost),
            ({ _, _ in ["ok": ["accountId": "fixture-other", "hostId": hostId, "nonce": "n", "pairingId": ""]] }, .identityMismatch),
            ({ _, _ in ["ok": ["accountId": account, "hostId": phone, "nonce": "n", "pairingId": ""]] }, .identityMismatch),
            ({ _, _ in ["ok": ["accountId": account, "hostId": hostId, "nonce": "", "pairingId": ""]] }, .invalidChallenge),
            ({ _, _ in ["ok": ["accountId": account, "hostId": hostId, "nonce": "n", "pairingId": "invite"]] }, .invalidChallenge),
        ]
        let unavailable = DirectControlKeys(load: { _ in XCTFail("don't read keys before validating the challenge"); return nil },
                                            add: { _, _ in XCTFail("don't generate a key here"); return false })
        for (challenge, expected) in challenges {
            let host = FakeRelayHost(challenge: challenge)
            let client = relay(host, keys: unavailable)
            do {
                let _: AnyReply = try await client.call(method: "UploadCommit", params: ["uploadId": "fixture"])
                XCTFail("a bad challenge must not reach a protected action")
            } catch {
                XCTAssertEqual(error as? DirectControlError, expected)
            }
            await client.close()
            XCTAssertEqual(host.requests.map(\.method), [challengeMethod])
        }
    }

    func testPairingLinkBindsTheFreshChallengeBeforeReadingTheKey() async throws {
        let keys = DirectControlKeys(load: { _ in XCTFail("stale link read a key"); return seed },
                                     add: { _, _ in XCTFail("stale link created a key"); return false })
        let host = FakeRelayHost(answer: { _ in [["ok": ["code": "2673-1f9c-b310"]]] })
        let stale = relay(host, keys: keys)
        do {
            _ = try await stale.offerDirectControlPairing(expectedPairingId: "older-invitation")
            XCTFail("a new invitation must not take the place of the one in the link")
        } catch {
            XCTAssertTrue(error is DirectControlError)
        }
        await stale.close()
        XCTAssertEqual(host.requests.map(\.method), [challengeMethod])

        let current = relay(host)
        let code = try await current.offerDirectControlPairing(expectedPairingId: "fixture-invitation")
        await current.close()
        XCTAssertEqual(code, "2673-1f9c-b310")
        XCTAssertEqual(host.requests.map(\.method), [challengeMethod, challengeMethod, offerMethod])
        try assertProof(XCTUnwrap(host.requests.last), outer: offerMethod, method: offerMethod,
                        body: [:], nonce: "fixture-2", purpose: .pair)
    }

    func testKeychainFailureNeverSendsAnOffer() async throws {
        let host = FakeRelayHost()
        let keys = DirectControlKeys(load: { _ in nil }, add: { _, _ in throw DirectControlError.keyUnavailable })
        let client = relay(host, keys: keys)
        do {
            _ = try await client.offerDirectControlPairing()
            XCTFail("signing with an unpersisted key would strand the pairing")
        } catch { XCTAssertEqual(error as? DirectControlError, .keyUnavailable) }
        await client.close()
        XCTAssertEqual(host.requests.map(\.method), [challengeMethod])
    }

    func testPairingOffersPossessionAndChecksTheComparisonCodeItself() async throws {
        for returned in ["2673-1f9c-b310", "0000-0000-0000"] {
            let host = FakeRelayHost { _ in [["ok": ["code": returned]]] }
            let client = relay(host)
            do {
                let code = try await client.offerDirectControlPairing()
                XCTAssertEqual(code, "2673-1f9c-b310")
                XCTAssertEqual(returned, code)
            } catch {
                XCTAssertNotEqual(returned, "2673-1f9c-b310")
                XCTAssertEqual(error as? DirectControlError, .codeMismatch)
            }
            await client.close()
            let requests = host.requests
            XCTAssertEqual(requests.map(\.method), [challengeMethod, offerMethod])
            XCTAssertEqual(requests.first?.params as? [String: String], ["purpose": "pair"])
            try assertProof(XCTUnwrap(requests.last), outer: offerMethod, method: offerMethod,
                            body: [:], nonce: "fixture-1", purpose: .pair)
        }
    }

    func testAnImageUploadKeepsThePhoneLabelOnChunksAndRequiresProofToCommit() async throws {
        let host = FakeRelayHost { method in
            method == "UploadCommit" ? [["ok": ["path": "/fixture/uploads/synthetic.png"]]] : [["ok": ["ok": true]]]
        }
        let client = relay(host)
        let path = try await uploadAttachmentChunked(relay: client, name: "synthetic.png",
                                                     data: Data(repeating: 0x5A, count: 64), uploadId: "fixture-upload")
        await client.close()
        XCTAssertEqual(path, "/fixture/uploads/synthetic.png")
        let requests = host.requests
        XCTAssertEqual(requests.map(\.method), ["UploadChunk", challengeMethod, actionMethod])
        XCTAssertEqual(requests.first?.params[RelayCaller.param] as? String, phone)
        try assertProof(XCTUnwrap(requests.last), method: "UploadCommit",
                        body: ["uploadId": "fixture-upload", "fileName": "synthetic.png"], nonce: "fixture-2")
    }

    func testDirectControlUsesThePhoneKeyAndKeepsTheHostRefusal() async throws {
        let host = FakeRelayHost { method in method == "UploadCommit" ? [["err": consentRefusal]] : [["ok": ["ok": true]]] }
        let client = relay(host)
        let draftId = "fixture-upload"
        var proofs: [DirectControlV1.Envelope] = []
        for attempt in 1...2 { // initial tap and an explicit retry of the retained draft
            do {
                _ = try await uploadAttachmentChunked(relay: client, name: "synthetic.png",
                                                      data: Data(repeating: 0x5A, count: 8), uploadId: draftId)
                XCTFail("a refused commit must throw")
            } catch { XCTAssertEqual(describeUserFacingError(error), consentRefusal) }
            XCTAssertEqual(host.requests.map(\.method), (1...attempt).flatMap { _ in ["UploadChunk", challengeMethod, actionMethod] })
            proofs.append(try assertProof(XCTUnwrap(host.requests.last), method: "UploadCommit",
                                          body: ["uploadId": draftId, "fileName": "synthetic.png"], nonce: "fixture-\(3 * attempt - 1)"))
        }
        await client.close()
        XCTAssertEqual(proofs[0].body, proofs[1].body, "Allow once compares the same input")
        XCTAssertNotEqual(proofs[0].signature, proofs[1].signature, "a retry needs a fresh proof")
    }

    func testPairingAndRemoteControlOffRefusalsHaveDifferentRemedies() async throws {
        let notPaired = "Direct control pairing required."
        let remoteOff = "Remote control is off. Turn it on in Settings → Devices on the host."
        for reason in [notPaired, remoteOff] {
            let host = FakeRelayHost { _ in [["err": reason]] }
            let client = relay(host)
            do {
                let _: AnyReply = try await client.call(method: "OpenTerminal", params: [:])
                XCTFail("the refusal must reach the caller")
            } catch RelayError.rpc(let wireReason) {
                XCTAssertEqual(wireReason, reason)
                let message = describeUserFacingError(RelayError.rpc(wireReason))
                if reason == notPaired {
                    XCTAssertTrue(message.contains("Pair a device"))
                    XCTAssertTrue(message.contains("send an offer"))
                } else {
                    XCTAssertEqual(message, remoteOff)
                }
            }
            await client.close()
            XCTAssertEqual(host.requests.map(\.method), [challengeMethod, actionMethod])
        }
    }

    @MainActor
    func testSwitchingABranchSignsWithThePhoneKey() async throws {
        let host = FakeRelayHost { _ in [["ok": ["branch": "feature/synthetic"]]] }
        let store = workspace(host)
        let error = await store.switchRef(deviceId: hostId, repoPath: "/fixture/repo", refName: "feature/synthetic")
        await store.relay(for: hostId).close()
        XCTAssertNil(error)
        try assertProof(XCTUnwrap(host.requests.last), method: "SwitchRef",
                        body: ["repoPath": "/fixture/repo", "refName": "feature/synthetic"], nonce: "fixture-1")
    }

    @MainActor
    func testARefusedBranchSwitchSaysWhy() async throws {
        let host = FakeRelayHost { _ in [["err": consentRefusal]] }
        let store = workspace(host)
        let error = await store.switchRef(deviceId: hostId, repoPath: "/fixture/repo", refName: "main")
        await store.relay(for: hostId).close()
        XCTAssertEqual(error, consentRefusal)
    }

    @MainActor
    func testCreatingAWorktreeSignsWithThePhoneKeyAndReturnsItsPath() async throws {
        let host = FakeRelayHost { _ in [["ok": ["path": "/fixture/worktrees/one"]]] }
        let store = workspace(host)
        let outcome = await store.createWorktree(deviceId: hostId, spaceId: "fixture-space",
                                                 repoPath: "/fixture/repo", branch: "main")
        await store.relay(for: hostId).close()
        XCTAssertEqual(outcome, .created(path: "/fixture/worktrees/one"))
        try assertProof(XCTUnwrap(host.requests.last), method: "CreateWorktree",
                        body: ["repoPath": "/fixture/repo", "branch": "main", "spaceId": "fixture-space"], nonce: "fixture-1")
    }

    @MainActor
    func testWorktreeCreationDoesNotReportSuccessForARefusalOrLostChallenge() async throws {
        let refused = FakeRelayHost { _ in [["err": consentRefusal]] }
        let unavailable = FakeRelayHost(offlineOnce: [challengeMethod])
        for host in [refused, unavailable] {
            let store = workspace(host)
            let outcome = await store.createWorktree(deviceId: hostId, spaceId: "fixture-space",
                                                     repoPath: "/fixture/repo", branch: "main")
            await store.relay(for: hostId).close()
            XCTAssertEqual(outcome, .refused(host === refused ? consentRefusal : "The device is offline"))
        }
        XCTAssertEqual(unavailable.requests.map(\.method), [challengeMethod])
    }
}
