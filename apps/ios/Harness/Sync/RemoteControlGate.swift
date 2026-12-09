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

    /// What a refused send says, for a surface that has no notice of its own
    /// (the Watch, Voice Mode): the notice's sentence. Nil when open.
    var refusal: String? {
        guard case .remoteControlOff(let host) = self else { return nil }
        return RemoteControlGate.accessibilityLabel(host: host)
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
    /// The longest host name the notice repeats; a longer one is cut with "…".
    static let hostLabelMaxCharacters = 60

    /// A device name as the notice says it. The name is whatever that device
    /// registered, so it is plain text on one line: control characters and
    /// line breaks become single spaces, bidirectional controls (which could
    /// turn the rest of the sentence around) are dropped, and it is cut at
    /// `hostLabelMaxCharacters`. Blank reads as the fallback.
    static func hostLabel(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in name.unicodeScalars {
            let properties = scalar.properties
            if properties.isBidiControl { continue }
            if properties.isWhitespace || properties.generalCategory == .control {
                pendingSpace = !scalars.isEmpty
                continue
            }
            if pendingSpace {
                scalars.append(" ")
                pendingSpace = false
            }
            scalars.append(scalar)
        }
        var label = String(scalars)
        if label.count > hostLabelMaxCharacters {
            label = String(label.prefix(hostLabelMaxCharacters - 1))
                .trimmingCharacters(in: .whitespaces) + "…"
        }
        return label.isEmpty ? hostFallback : label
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

    /// Reads a `GetRemoteControl` reply as the relay decoded it: an object, or
    /// `.failed` for anything else.
    static func answer(value: JSONValue) -> RemoteControlAnswer {
        guard case .object(let fields) = value else { return .failed }
        return answer(reply: fields.mapValues(\.remoteControlFoundation))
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

    /// Whether a composer that has just opened should ask: `needsCheck`, or
    /// the last check learned nothing (the host was unreachable or failed), so
    /// a host that has come back is asked rather than trusted open for
    /// `staleAfterMs`.
    static func checkOnOpen(check: RemoteControlCheck?, activeSinceMs: Int64, nowMs: Int64,
                            checking: Bool) -> Bool {
        if needsCheck(check: check, activeSinceMs: activeSinceMs, nowMs: nowMs, checking: checking) {
            return true
        }
        guard !checking, let check else { return false }
        return check.answer == .unreachable || check.answer == .failed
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
    /// Bumped each time the app becomes active. A check asked in an earlier
    /// foreground period may answer after the return; its answer describes
    /// the host before the app went away, so it is dropped, never stamped as new.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var inFlight: [String: (generation: Int, task: Task<Void, Never>)] = [:]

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

    /// Whether a composer for this host that has just opened should ask
    /// (`RemoteControlGate.checkOnOpen`).
    func checkOnOpen(_ hostDeviceId: String) -> Bool {
        RemoteControlGate.checkOnOpen(check: checks[hostDeviceId], activeSinceMs: activeSinceMs,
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
        if let running = inFlight[hostDeviceId], running.generation == generation {
            await running.task.value
            return
        }
        checking.insert(hostDeviceId)
        let asked = generation
        // Unstructured, so a composer that goes away mid-check (its `.task`
        // cancelled) still records the answer and frees the host for the next check.
        let task = Task { @MainActor [fetch, now] in
            let answer = await fetch(hostDeviceId)
            // Asked before the app last became active: the answer is from
            // then, and a newer check (or none) owns this host now.
            guard self.generation == asked else { return }
            self.checks[hostDeviceId] = RemoteControlCheck(answer: answer, receivedAtMs: now())
            self.inFlight[hostDeviceId] = nil
            self.checking.remove(hostDeviceId)
        }
        inFlight[hostDeviceId] = (asked, task)
        await task.value
    }

    /// The app came back to the foreground: every earlier answer is stale, a
    /// check still in flight from before is disowned, and the hosts whose
    /// composers are on screen are asked again.
    func appBecameActive(visibleHosts: [String]) async {
        generation &+= 1
        checking.subtract(inFlight.keys)
        inFlight.removeAll()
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

extension JSONValue {
    /// The value as JSONSerialization would give it, for `RemoteControlGate.answer(reply:)`:
    /// a JSON boolean stays a `Bool`, and a number is an `NSNumber` that is not one.
    var remoteControlFoundation: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return NSNumber(value: i)
        case .double(let d): return NSNumber(value: d)
        case .string(let s): return s
        case .array(let a): return a.map(\.remoteControlFoundation)
        case .object(let o): return o.mapValues(\.remoteControlFoundation)
        }
    }
}
