// How the phone names itself on a relayed request (#418, #421, #422).
//
// A host reads the caller of a relayed ControlRpc request from its params
// only; the relay's `from` header is a connection id, not a device. A gated
// method (UploadCommit, the terminal calls, SwitchRef, CreateWorktree,
// QueueCommand, ...) that names no device is refused outright, so
// `DeviceRelayClient` stamps this phone's id on every call and stream. The
// rule is shared with the computer's engine (`harness_rpc::stamp_relay_caller`)
// through apps/parity/vectors/relay-caller.json; the plan is
// docs/test-plans/ios-relay-caller-id.md.

import Foundation

enum RelayCaller {
    /// The params key that names the sending device. The same key
    /// `RemoteControlGate.callerParam` uses.
    static let param = "relayDeviceId"
    /// The placeholder id a host never treats as a device.
    static let unknownCaller = "unknown"

    /// Whether `id` names a device a host could approve: non-empty after
    /// trimming whitespace, and not the placeholder. The engine's
    /// `relay_caller_identified` is the same rule.
    static func usable(_ id: String) -> Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && id != unknownCaller
    }

    /// `params` with this device named under `param`, per the shared rule:
    /// a usable caller already there is kept; otherwise this device's id is
    /// set, unless it is not usable itself, when the params go as they are.
    /// Every other key is payload and never changes.
    static func stamp(_ params: [String: Any], deviceId: String) -> [String: Any] {
        if let current = params[param] as? String, usable(current) { return params }
        guard usable(deviceId) else { return params }
        var stamped = params
        stamped[param] = deviceId
        return stamped
    }

    /// The same rule over any JSON value (what the vector holds): a value
    /// that is not an object goes as it is.
    static func stamp(json params: Any, deviceId: String) -> Any {
        guard let object = params as? [String: Any] else { return params }
        return stamp(object, deviceId: deviceId)
    }
}
