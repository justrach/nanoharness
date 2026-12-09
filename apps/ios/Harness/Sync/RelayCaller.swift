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

    /// `params` with this device named under `param`, per the shared rule.
    static func stamp(_ params: [String: Any], deviceId: String) -> [String: Any] {
        // Test author's stub: returns the params unchanged. The implementer
        // writes the rule.
        params
    }

    /// The same rule over any JSON value (what the vector holds): a value
    /// that is not an object goes as it is.
    static func stamp(json params: Any, deviceId: String) -> Any {
        // Test author's stub: returns the params unchanged.
        params
    }
}
