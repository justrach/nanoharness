import CryptoKit
import XCTest
@testable import Harness

final class DirectControlVectorTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Vector: Decodable {
            let purpose: DirectControlV1.Purpose
            let envelope: DirectControlV1.Envelope
            let messageHex: String
        }
        let version: Int
        let fixtureSeedHex: String
        let pairingCode: String
        let vectors: [Vector]
    }

    private func hex(_ bytes: Data) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    func testSharedDirectControlVectorsSignTheExactBodyBytes() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("protocol/desktop/direct-control-v1.json")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        XCTAssertEqual(fixture.version, 1)
        let seed = Data((0..<32).map(UInt8.init))
        XCTAssertEqual(hex(seed), fixture.fixtureSeedHex)
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        XCTAssertEqual(fixture.vectors.count, 3)
        for vector in fixture.vectors {
            let expected = vector.envelope
            let route = DirectControlV1.Route(accountId: expected.accountId, hostId: expected.hostId,
                                               deviceId: expected.deviceId)
            let challenge = DirectControlV1.Challenge(accountId: expected.accountId, hostId: expected.hostId,
                                                      nonce: expected.nonce, pairingId: expected.pairingId)
            // Includes whitespace and non-ASCII; signing must not parse/re-encode it.
            let body = try XCTUnwrap(Data(base64Encoded: expected.body))
            let signed = try DirectControlV1.Envelope(expected: route, challenge: challenge, purpose: vector.purpose,
                                                       operationId: expected.operationId, method: expected.method,
                                                       body: body, key: key)
            XCTAssertEqual(signed.publicKey, expected.publicKey, expected.method)
            XCTAssertEqual(signed.body, expected.body, expected.method)
            let message = try signed.signingMessage(purpose: vector.purpose, body: body)
            XCTAssertEqual(hex(message), vector.messageHex)
            // CryptoKit can randomize the Ed25519 nonce. Both the Rust fixture
            // and the phone's signature must verify over the exact same bytes.
            for signature in [expected.signature, signed.signature] {
                let bytes = try XCTUnwrap(Data(base64Encoded: signature))
                XCTAssertEqual(bytes.count, 64)
                XCTAssertEqual(bytes.base64EncodedString(), signature)
                XCTAssertTrue(key.publicKey.isValidSignature(bytes, for: message), expected.method)
            }
            if vector.purpose == .pair { XCTAssertEqual(try signed.pairingCode(), fixture.pairingCode) }
        }
    }

    func testRoutesCompareExactUTF8() throws {
        let route = DirectControlV1.Route(accountId: "café", hostId: "fixture", deviceId: "phone")
        let challenge = DirectControlV1.Challenge(accountId: "cafe\u{301}", hostId: "fixture", nonce: "n", pairingId: "")
        XCTAssertThrowsError(try challenge.validate(expected: route, purpose: .action)) {
            XCTAssertEqual($0 as? DirectControlError, .identityMismatch)
        }
    }

    func testPhoneKeyPersistsAndIsScopedToAccountAndDevice() throws {
        let store = MemoryKeys()
        let first = try store.keys.signingKey(accountId: "fixture-acct", deviceId: "fixture-phone")
        let reopened = try store.keys.signingKey(accountId: "fixture-acct", deviceId: "fixture-phone")
        let account = try store.keys.signingKey(accountId: "fixture-other", deviceId: "fixture-phone")
        let device = try store.keys.signingKey(accountId: "fixture-acct", deviceId: "fixture-tablet")
        XCTAssertEqual(first.rawRepresentation, reopened.rawRepresentation)
        XCTAssertNotEqual(first.rawRepresentation, account.rawRepresentation)
        XCTAssertNotEqual(first.rawRepresentation, device.rawRepresentation)
        XCTAssertEqual(store.count, 3)
    }

    func testDuplicateAddUsesOnlyThePersistedWinner() throws {
        let winner = Data(repeating: 0x3a, count: 32)
        let store = MemoryKeys()
        let keys = DirectControlKeys(load: store.load, add: { scope, _ in
            _ = store.add(scope, winner)
            return false
        })
        let key = try keys.signingKey(accountId: "fixture-acct", deviceId: "fixture-phone")
        XCTAssertEqual(key.rawRepresentation, winner)
    }
}

private final class MemoryKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    var count: Int { lock.withLock { values.count } }
    var keys: DirectControlKeys { .init(load: load, add: add) }
    @Sendable func load(_ scope: String) -> Data? { lock.withLock { values[scope] } }
    @Sendable func add(_ scope: String, _ data: Data) -> Bool {
        lock.withLock {
            guard values[scope] == nil else { return false }
            values[scope] = data
            return true
        }
    }
}
