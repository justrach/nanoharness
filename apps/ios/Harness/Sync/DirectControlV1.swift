import CryptoKit
import Foundation
import Security

/// protocol/desktop/direct-control-v1.md. This identity is independent of chat2 and vault keys.
enum DirectControlV1 {
    static let challengeMethod = "DirectControlChallengeV1"
    static let offerMethod = "DirectControlOfferV1"
    static let callMethod = "DirectControlCallV1"

    // crates/rpc/src/remote_control.rs: relay_first_action_method, including
    // the terminal output subscription. Readiness/status and other reads stay unchanged.
    static let protectedMethods: Set<String> = [
        "QueueCommand", "RelayCommand", "OpenTerminal", "SubscribeTerminal",
        "WriteTerminal", "ResizeTerminal", "CloseTerminal", "WriteWorkspaceFile",
        "AddRepo", "CloneRepo", "CreateRepo", "FetchAll", "SwitchRef", "CreateWorktree",
        "DeleteWorktree", "GraffWorktreeAction", "UpsertProjectAction", "DeleteProjectAction",
        "RunProjectAction", "MergeChangeRequest", "McpServerAction", "InvokeNativeExtension",
        "BotAction", "RunBot", "UploadCommit", "ApplyCheckoutGitAction",
        "DiscardWorkingTree", "DiscardWorkingTreeFile",
    ]

    enum Purpose: String, Codable {
        case pair, action
    }

    struct Route {
        let accountId: String
        let hostId: String
        let deviceId: String
    }

    struct Challenge: Decodable {
        let accountId: String
        let hostId: String
        let nonce: String
        let pairingId: String

        func validate(expected: Route, purpose: Purpose) throws {
            // Swift String equality folds canonically equivalent Unicode; the wire IDs are bytes.
            guard !expected.accountId.isEmpty, !expected.hostId.isEmpty, RelayCaller.usable(expected.deviceId),
                  accountId.utf8.elementsEqual(expected.accountId.utf8),
                  hostId.utf8.elementsEqual(expected.hostId.utf8) else {
                throw DirectControlError.identityMismatch
            }
            guard !nonce.isEmpty, (purpose == .action) == pairingId.isEmpty else {
                throw DirectControlError.invalidChallenge
            }
        }
    }

    struct Envelope: Codable, Equatable {
        let accountId: String
        let hostId: String
        let deviceId: String
        let publicKey: String
        let pairingId: String
        let nonce: String
        let operationId: String
        let method: String
        let body: String
        private(set) var signature: String

        init(expected: Route, challenge: Challenge, purpose: Purpose, operationId: String,
             method: String, body: Data, key: Curve25519.Signing.PrivateKey) throws {
            try challenge.validate(expected: expected, purpose: purpose)
            accountId = expected.accountId
            hostId = expected.hostId
            deviceId = expected.deviceId
            publicKey = key.publicKey.rawRepresentation.base64EncodedString()
            pairingId = challenge.pairingId
            nonce = challenge.nonce
            self.operationId = operationId
            self.method = method
            self.body = body.base64EncodedString()
            signature = ""
            signature = try key.signature(for: signingMessage(purpose: purpose, body: body)).base64EncodedString()
        }

        func signingMessage(purpose: Purpose, body: Data) throws -> Data {
            var bytes = try DirectControlV1.fields([
                purpose.rawValue, accountId, hostId, deviceId, publicKey, pairingId, nonce, operationId, method,
            ], domain: "codegraff/direct-control/v1")
            bytes.append(contentsOf: SHA256.hash(data: body))
            return bytes
        }

        func pairingCode() throws -> String {
            let bytes = try DirectControlV1.fields([accountId, hostId, pairingId, deviceId, publicKey],
                                                   domain: "codegraff/direct-pair/v1")
            let hex = SHA256.hash(data: bytes).prefix(6).map { String(format: "%02x", $0) }.joined()
            return [hex.prefix(4), hex.dropFirst(4).prefix(4), hex.suffix(4)].joined(separator: "-")
        }

        var params: [String: String] {
            ["accountId": accountId, "hostId": hostId, "deviceId": deviceId, "publicKey": publicKey,
             "pairingId": pairingId, "nonce": nonce, "operationId": operationId, "method": method,
             "body": body, "signature": signature]
        }
    }

    static func actionBody(_ params: [String: Any]) throws -> Data {
        // Encode once. These are both the signed bytes and the entire dispatch input.
        try JSONSerialization.data(withJSONObject: params, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    fileprivate static func fields(_ fields: [String], domain: String) throws -> Data {
        var message = Data(domain.utf8)
        message.append(0)
        for field in fields {
            let bytes = field.utf8
            guard var count = UInt32(exactly: bytes.count)?.bigEndian else {
                throw DirectControlError.invalidChallenge
            }
            withUnsafeBytes(of: &count) { message.append(contentsOf: $0) }
            message.append(contentsOf: bytes)
        }
        return message
    }
}

enum DirectControlError: LocalizedError, Equatable {
    case unsupportedHost, identityMismatch, invalidChallenge, keyUnavailable, codeMismatch
    case actionUnconfirmed, offerUnconfirmed, replacedInvitation

    var errorDescription: String? {
        switch self {
        case .unsupportedHost:
            "Update CodeGraff on the selected host to use direct controls."
        case .identityMismatch:
            "The selected host could not be verified. Make sure both devices are signed in to the same account."
        case .invalidChallenge:
            "The host sent an invalid verification challenge. Nothing was sent after the challenge."
        case .replacedInvitation:
            "This pairing link has expired. Scan the current code on the computer or copy its new link."
        case .keyUnavailable:
            "This device’s direct control key is unavailable. Unlock this device before trying again."
        case .codeMismatch:
            "The pairing codes did not match. Do not confirm on the host. Cancel the invitation and start a new one there."
        case .actionUnconfirmed:
            "The host did not confirm the action. Check the result on the host before trying again."
        case .offerUnconfirmed:
            "The host did not confirm receipt of the pairing offer. Cancel the invitation and start a new one on the host."
        }
    }
}

/// No deferred writes or temporary signing keys: a key can only be used if it
/// was persisted. Add-if-absent makes the first creation safe across clients.
struct DirectControlKeys: Sendable {
    let load: @Sendable (String) throws -> Data?
    /// Returns false only when another writer already created the item.
    let add: @Sendable (String, Data) throws -> Bool

    func signingKey(accountId: String, deviceId: String) throws -> Curve25519.Signing.PrivateKey {
        do {
            let bytes = try DirectControlV1.fields([accountId, deviceId], domain: "codegraff/direct-control-key/v1")
            let scope = Data(SHA256.hash(data: bytes)).base64EncodedString()
            if let stored = try load(scope) { return try .init(rawRepresentation: stored) }
            let key = Curve25519.Signing.PrivateKey()
            if try add(scope, key.rawRepresentation) { return key }
            guard let winner = try load(scope) else { throw DirectControlError.keyUnavailable }
            return try .init(rawRepresentation: winner)
        } catch {
            throw DirectControlError.keyUnavailable
        }
    }

    static let keychain = Self(load: { scope in
        var query = keyQuery(scope)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = found as? Data else {
            throw DirectControlError.keyUnavailable
        }
        return bytes
    }, add: { scope, bytes in
        var query = keyQuery(scope)
        query[kSecValueData as String] = bytes
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        switch SecItemAdd(query as CFDictionary, nil) {
        case errSecSuccess: return true
        case errSecDuplicateItem: return false
        default: throw DirectControlError.keyUnavailable
        }
    })

    private static func keyQuery(_ scope: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "harness.codegraff.ios.direct-control.v1",
         kSecAttrAccount as String: scope,
         kSecAttrSynchronizable as String: false]
    }
}
