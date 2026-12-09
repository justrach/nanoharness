// The composer's remote-control gate (#379). A chat hosted on a computer whose
// Settings → Devices → Allow remote control is off parks every prompt this
// phone sends until a person on that computer approves it. Rather than let a
// prompt go and then show a bare "Waiting for <host> to start it", the phone
// asks the host first (`GetRemoteControl`, a probe the host relay serves
// while remote control is off) and, only when the host confirms it would
// park this phone's prompts, closes the composer with an explanation and a
// Check again button.
//
// The rule is pure and shared as data: apps/parity/vectors/remote-control-gate.json
// (ParityTests.swift here; crates/rpc/src/remote_control.rs for the host's
// replies). The gate is a courtesy, never the enforcement: the host's own
// admission (crates/rpc/src/remote_control.rs `admit_remote_command`) still
// decides, and requests already pending keep the host's approval flow.
//
// Test-author stubs: every function below returns a wrong answer and every
// string is empty, so the tests in RemoteControlGateTests.swift and
// ParityTests.swift compile and fail. The implementer fills them in from the
// vector and docs/test-plans/ios-remote-control-off.md.

import Foundation

/// The host's latest answer to `GetRemoteControl`, as the phone holds it.
enum RemoteControlAnswer: Equatable, Sendable {
    /// `enabled: true`.
    case on
    /// `enabled: false`. `deviceAllowed` is the host's word on whether it runs
    /// this phone's prompts anyway (Always allow, or a cloud sandbox); nil when
    /// the host did not say (an engine from before #379).
    case off(deviceAllowed: Bool?)
    /// The host is offline, the relay is not connected, or the call timed out.
    case unreachable
    /// The host answered with an error, or with something that is not a status.
    case failed
}

/// One answer and when this phone received it (epoch ms, this phone's clock).
struct RemoteControlCheck: Equatable, Sendable {
    var answer: RemoteControlAnswer
    var receivedAtMs: Int64
}

/// What the composer shows and whether it may submit.
enum ComposerGate: Equatable, Sendable {
    /// Today's composer and today's wording.
    case open
    /// The host confirmed it would park this phone's prompts. `host` is the
    /// display name the notice names (already trimmed, or the fallback).
    case remoteControlOff(host: String)

    /// Whether a new prompt or follow-up may be submitted.
    var maySubmit: Bool {
        true // stub
    }
}

enum RemoteControlGate {
    /// The ControlRpc method the phone asks.
    static let method = ""  // stub
    /// The params key that names this phone to the host.
    static let callerParam = ""  // stub
    /// The check's deadline; a slower host keeps today's composer.
    static let checkTimeoutSeconds: UInt64 = 0  // stub
    /// An answer this old is not trusted, whatever it said.
    static let staleAfterMs: Int64 = 0  // stub

    // MARK: Copy (apps/parity/vectors/remote-control-gate.json `copy`)

    static let title = ""  // stub
    static let checkAgain = ""  // stub
    static let checking = ""  // stub
    static let placeholder = ""  // stub
    /// The host's name when its device row has none.
    static let hostFallback = ""  // stub

    /// The notice's instruction, naming the host.
    static func body(host: String) -> String {
        "" // stub
    }

    /// The notice as one VoiceOver element.
    static func accessibilityLabel(host: String) -> String {
        "" // stub
    }

    /// The disabled send button's VoiceOver hint.
    static func sendHint(host: String) -> String {
        "" // stub
    }

    /// The Check again button's label while a check is or is not in flight.
    static func checkAgainLabel(checking: Bool) -> String {
        "" // stub
    }

    // MARK: The check

    /// Params for `GetRemoteControl`: this phone's device id under
    /// `callerParam`, and nothing else.
    static func params(phoneDeviceId: String) -> [String: Any] {
        [:] // stub
    }

    /// Reads a `GetRemoteControl` reply.
    static func answer(reply: [String: Any]) -> RemoteControlAnswer {
        .on // stub
    }

    /// Reads a failed `GetRemoteControl` call.
    static func answer(error: Error) -> RemoteControlAnswer {
        .on // stub
    }

    // MARK: The decision

    /// What the composer shows. Closed only on a fresh `off(deviceAllowed: false)`
    /// received in this foreground period (at or after `activeSinceMs`), younger
    /// than `staleAfterMs` and not from the future, while the phone is online and
    /// the host is not known to be offline. Everything else is `.open`.
    static func gate(check: RemoteControlCheck?, activeSinceMs: Int64, nowMs: Int64,
                     hostStatus: HostStatus, phoneOnline: Bool, hostName: String) -> ComposerGate {
        .open // stub
    }

    /// Whether the composer should ask the host now: nothing fresh is known and
    /// no check is in flight.
    static func needsCheck(check: RemoteControlCheck?, activeSinceMs: Int64, nowMs: Int64,
                           checking: Bool) -> Bool {
        false // stub
    }
}

/// Holds each host's latest answer in memory (never on disk) and runs the
/// checks: when a composer opens, on Check again, after a send, and for the
/// visible hosts when the app comes back to the foreground. One check per host
/// at a time.
@MainActor
@Observable
final class RemoteControlMonitor {
    typealias Fetch = @MainActor (_ hostDeviceId: String) async -> RemoteControlAnswer

    private let fetch: Fetch
    private let now: @MainActor () -> Int64
    /// When the app last became active (epoch ms); answers from before it are stale.
    private(set) var activeSinceMs: Int64 = 0

    init(fetch: @escaping Fetch, now: @escaping @MainActor () -> Int64 = { nowMs() }) {
        self.fetch = fetch
        self.now = now
    }

    /// The latest answer for a host, fresh or not.
    func check(for hostDeviceId: String) -> RemoteControlCheck? {
        nil // stub
    }

    /// Whether a check for this host is in flight.
    func isChecking(_ hostDeviceId: String) -> Bool {
        false // stub
    }

    /// Ask the host now (composer open, Check again, after a send). A second
    /// call while one is in flight waits for it instead of asking again.
    func refresh(_ hostDeviceId: String) async {
        // stub
    }

    /// The app came back to the foreground: every earlier answer is stale, and
    /// the hosts whose composers are on screen are asked again.
    func appBecameActive(visibleHosts: [String]) async {
        // stub
    }

    /// `RemoteControlGate.gate` for a host, with this monitor's answer and clock.
    func gate(for hostDeviceId: String, hostName: String, hostStatus: HostStatus,
              phoneOnline: Bool) -> ComposerGate {
        .open // stub
    }
}
