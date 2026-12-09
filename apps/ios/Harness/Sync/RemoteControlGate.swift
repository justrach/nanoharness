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
        self == .open
    }
}

enum RemoteControlGate {
    /// The ControlRpc method the phone asks.
    static let method = "GetRemoteControl"
    /// The params key that names this phone to the host.
    static let callerParam = "relayDeviceId"
    /// The check's deadline; a slower host keeps today's composer.
    static let checkTimeoutSeconds: UInt64 = 5
    /// An answer this old is not trusted, whatever it said.
    static let staleAfterMs: Int64 = 300_000

    // MARK: Copy (apps/parity/vectors/remote-control-gate.json `copy`)

    static let title = "Remote control is off"
    static let checkAgain = "Check again"
    static let checking = "Checking…"
    static let placeholder = "Sending unavailable"
    /// The host's name when its device row has none.
    static let hostFallback = "the computer this chat runs on"

    /// A device name as the notice says it: trimmed, or the fallback.
    static func hostLabel(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? hostFallback : trimmed
    }

    /// The notice's instruction, naming the host.
    static func body(host: String) -> String {
        "To send a prompt, open Settings → Devices on \(host) and turn on Allow remote control."
    }

    /// The notice as one VoiceOver element.
    static func accessibilityLabel(host: String) -> String {
        "\(title). \(body(host: host))"
    }

    /// The disabled send button's VoiceOver hint.
    static func sendHint(host: String) -> String {
        "Unavailable: remote control is off on \(host)."
    }

    /// The Check again button's label while a check is or is not in flight.
    static func checkAgainLabel(checking: Bool) -> String {
        checking ? Self.checking : checkAgain
    }

    // MARK: The check

    /// Params for `GetRemoteControl`: this phone's device id under
    /// `callerParam`, and nothing else.
    static func params(phoneDeviceId: String) -> [String: Any] {
        [callerParam: phoneDeviceId]
    }

    /// A JSON boolean, and only a boolean: `0`/`1` from JSONSerialization
    /// bridge to `Bool` too, and a host that sent a number did not say.
    private static func strictBool(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? number.boolValue : nil
        }
        return value as? Bool
    }

    /// Reads a `GetRemoteControl` reply.
    static func answer(reply: [String: Any]) -> RemoteControlAnswer {
        guard let enabled = strictBool(reply["enabled"]) else { return .failed }
        if enabled { return .on }
        // Anything but a boolean is the host not saying, which never blocks.
        return .off(deviceAllowed: strictBool(reply["deviceAllowed"]))
    }

    /// Reads a failed `GetRemoteControl` call.
    static func answer(error: Error) -> RemoteControlAnswer {
        switch error as? RelayError {
        case .hostOffline, .notConnected, .timeout: return .unreachable
        case .rpc, nil: return .failed
        }
    }

    // MARK: The decision

    /// Whether an answer was received in this foreground period (at or after
    /// `activeSinceMs`), is younger than `staleAfterMs` and is not from the future.
    static func isFresh(_ check: RemoteControlCheck, activeSinceMs: Int64, nowMs: Int64) -> Bool {
        check.receivedAtMs >= activeSinceMs
            && check.receivedAtMs <= nowMs
            && nowMs - check.receivedAtMs < staleAfterMs
    }

    /// What the composer shows. Closed only on a fresh `off(deviceAllowed: false)`
    /// received in this foreground period (at or after `activeSinceMs`), younger
    /// than `staleAfterMs` and not from the future, while the phone is online and
    /// the host is not known to be offline. Everything else is `.open`.
    static func gate(check: RemoteControlCheck?, activeSinceMs: Int64, nowMs: Int64,
                     hostStatus: HostStatus, phoneOnline: Bool, hostName: String) -> ComposerGate {
        guard let check, check.answer == .off(deviceAllowed: false),
              isFresh(check, activeSinceMs: activeSinceMs, nowMs: nowMs),
              phoneOnline, hostStatus != .offline else { return .open }
        return .remoteControlOff(host: hostLabel(hostName))
    }

    /// Whether the composer should ask the host now: nothing fresh is known and
    /// no check is in flight.
    static func needsCheck(check: RemoteControlCheck?, activeSinceMs: Int64, nowMs: Int64,
                           checking: Bool) -> Bool {
        guard !checking else { return false }
        guard let check else { return true }
        return !isFresh(check, activeSinceMs: activeSinceMs, nowMs: nowMs)
    }

    /// When a fresh answer stops being trusted (epoch ms), so a composer
    /// showing it can ask again then; nil when nothing fresh is held.
    static func expiresAtMs(check: RemoteControlCheck?, activeSinceMs: Int64, nowMs: Int64) -> Int64? {
        guard let check, isFresh(check, activeSinceMs: activeSinceMs, nowMs: nowMs) else { return nil }
        return check.receivedAtMs + staleAfterMs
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

    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let now: @MainActor () -> Int64
    /// When the app last became active (epoch ms); answers from before it are stale.
    private(set) var activeSinceMs: Int64 = 0
    private var checks: [String: RemoteControlCheck] = [:]
    private var checking: Set<String> = []
    @ObservationIgnored private var inFlight: [String: Task<Void, Never>] = [:]

    init(fetch: @escaping Fetch, now: @escaping @MainActor () -> Int64 = { nowMs() }) {
        self.fetch = fetch
        self.now = now
    }

    /// The latest answer for a host, fresh or not.
    func check(for hostDeviceId: String) -> RemoteControlCheck? {
        checks[hostDeviceId]
    }

    /// Whether a check for this host is in flight.
    func isChecking(_ hostDeviceId: String) -> Bool {
        checking.contains(hostDeviceId)
    }

    /// Whether a composer for this host should ask now (`RemoteControlGate.needsCheck`).
    func needsCheck(_ hostDeviceId: String) -> Bool {
        RemoteControlGate.needsCheck(check: checks[hostDeviceId], activeSinceMs: activeSinceMs,
                                     nowMs: now(), checking: isChecking(hostDeviceId))
    }

    /// When this host's answer stops being trusted (`RemoteControlGate.expiresAtMs`).
    func expiresAtMs(_ hostDeviceId: String) -> Int64? {
        RemoteControlGate.expiresAtMs(check: checks[hostDeviceId], activeSinceMs: activeSinceMs, nowMs: now())
    }

    /// Ask the host now (composer open, Check again, after a send). A second
    /// call while one is in flight waits for it instead of asking again.
    func refresh(_ hostDeviceId: String) async {
        guard !hostDeviceId.isEmpty else { return }
        if let running = inFlight[hostDeviceId] {
            await running.value
            return
        }
        checking.insert(hostDeviceId)
        // Unstructured, so a composer that goes away mid-check (its `.task`
        // cancelled) still records the answer and frees the host for the next check.
        let task = Task { @MainActor [fetch, now] in
            let answer = await fetch(hostDeviceId)
            self.checks[hostDeviceId] = RemoteControlCheck(answer: answer, receivedAtMs: now())
            self.inFlight[hostDeviceId] = nil
            self.checking.remove(hostDeviceId)
        }
        inFlight[hostDeviceId] = task
        await task.value
    }

    /// The app came back to the foreground: every earlier answer is stale, and
    /// the hosts whose composers are on screen are asked again.
    func appBecameActive(visibleHosts: [String]) async {
        activeSinceMs = now()
        var seen = Set<String>()
        let hosts = visibleHosts.filter { !$0.isEmpty && seen.insert($0).inserted }
        await withTaskGroup(of: Void.self) { group in
            for host in hosts {
                group.addTask { await self.refresh(host) }
            }
        }
    }

    /// `RemoteControlGate.gate` for a host, with this monitor's answer and clock.
    func gate(for hostDeviceId: String, hostName: String, hostStatus: HostStatus,
              phoneOnline: Bool) -> ComposerGate {
        RemoteControlGate.gate(check: checks[hostDeviceId], activeSinceMs: activeSinceMs, nowMs: now(),
                               hostStatus: hostStatus, phoneOnline: phoneOnline, hostName: hostName)
    }
}
