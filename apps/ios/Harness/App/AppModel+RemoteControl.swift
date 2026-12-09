// The composer's remote-control gate (#379), wired to the app: where the
// phone asks a chat's host `GetRemoteControl`, how the demo host answers, and
// the foreground re-check. The rule itself is RemoteControlGate.swift.

import Foundation

extension AppModel {
    /// The device a chat's prompts go to.
    func remoteControlHost(for chat: Chat, store: SessionStore?) -> String {
        store?.hostDeviceId ?? chat.deviceId
    }

    /// The host's device-row name, or "" when it has none (the notice then
    /// reads `RemoteControlGate.hostFallback`, never a raw id).
    func remoteControlHostName(_ deviceId: String) -> String {
        devices.first { $0.id == deviceId }?.name ?? ""
    }

    /// What a chat's composer shows: closed only on a fresh, confirmed
    /// "off, and this phone is not allowed" from its host.
    func composerGate(for chat: Chat, store: SessionStore?) -> ComposerGate {
        let host = remoteControlHost(for: chat, store: store)
        return remoteControl.gate(for: host, hostName: remoteControlHostName(host),
                                  hostStatus: hostStatus(host),
                                  phoneOnline: connectivity.state != .offline)
    }

    /// A prompt sent from off the composer (the Watch) obeys the host's latest
    /// answer as the composer would decide it now, whether or not that
    /// composer is on screen: the Watch says why it refused. The store's copy
    /// of the gate is the composer's and can be left closed from before the
    /// app went to the background; when the answer it rested on is no longer
    /// trusted it is brought up to date, so a send is never dropped on it.
    /// Returns the refusal, or nil when the prompt may go.
    func remoteControlRefusal(for chat: Chat, store: SessionStore) -> String? {
        let gate = composerGate(for: chat, store: store)
        if gate.maySubmit, !store.remoteControlGate.maySubmit {
            store.remoteControlGate = gate
        }
        return gate.refusal
    }

    /// A composer for this host came on screen (or went away): the hosts the
    /// foreground re-check asks.
    func remoteControlComposerVisible(_ hostDeviceId: String, _ visible: Bool) {
        guard !hostDeviceId.isEmpty else { return }
        let count = (remoteControlVisibleHosts[hostDeviceId] ?? 0) + (visible ? 1 : -1)
        remoteControlVisibleHosts[hostDeviceId] = count > 0 ? count : nil
    }

    /// Back from the background: every earlier answer is stale, and the hosts
    /// whose composers are on screen are asked again. A trip through
    /// `.inactive` alone (Control Center, a system alert) is not a return.
    func remoteControlForegrounded() {
        guard remoteControlBackgrounded else { return }
        remoteControlBackgrounded = false
        let visible = Array(remoteControlVisibleHosts.keys)
        Task { await remoteControl.appBecameActive(visibleHosts: visible) }
    }

    /// One `GetRemoteControl` over the host relay, naming this phone and
    /// nothing else, given up after `RemoteControlGate.checkTimeoutSeconds`
    /// in all (dial included). Every failure reads as unreachable or failed,
    /// which never closes the composer.
    func fetchRemoteControl(hostDeviceId: String) async -> RemoteControlAnswer {
        if demo != nil { return await demoRemoteControl(hostDeviceId: hostDeviceId) }
        guard let workspace, let phoneId = diagnosticsConfig?.deviceId, !phoneId.isEmpty else {
            return .unreachable
        }
        let relay = workspace.relay(for: hostDeviceId)
        let seconds = RemoteControlGate.checkTimeoutSeconds
        do {
            let reply = try await RemoteControlDeadline.run(seconds: seconds) {
                let value: JSONValue = try await relay.call(
                    method: RemoteControlGate.method,
                    params: RemoteControlGate.params(phoneDeviceId: phoneId),
                    timeoutSeconds: seconds, retry: false)
                return value
            }
            return RemoteControlGate.answer(value: reply)
        } catch {
            return RemoteControlGate.answer(error: error)
        }
    }

    /// The demo host (`dev-mac`) answers from launch flags:
    /// `-demo-remote-control-off` (off, this phone not allowed) and
    /// `-demo-remote-control-off-once` (off for the first check, then on).
    /// Without either, and for every other demo host, remote control is on.
    private func demoRemoteControl(hostDeviceId: String) async -> RemoteControlAnswer {
        try? await Task.sleep(for: .milliseconds(150))
        let args = ProcessInfo.processInfo.arguments
        guard hostDeviceId == "dev-mac" else { return .on }
        if args.contains("-demo-remote-control-off") {
            return .off(deviceAllowed: false)
        }
        if args.contains("-demo-remote-control-off-once"), demoRemoteControlOffRemaining > 0 {
            demoRemoteControlOffRemaining -= 1
            return .off(deviceAllowed: false)
        }
        return .on
    }
}

/// Runs `operation` and gives up after `seconds` with `RelayError.timeout`,
/// without waiting for it: a relay dial that hangs must not hold the answer.
enum RemoteControlDeadline {
    static func run<T: Sendable>(seconds: UInt64,
                                 _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = Once<T>()
        return try await withCheckedThrowingContinuation { continuation in
            once.set(continuation)
            let work = Task {
                do { once.resume(.success(try await operation())) } catch { once.resume(.failure(error)) }
            }
            Task {
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                once.resume(.failure(RelayError.timeout))
                work.cancel()
            }
        }
    }

    private final class Once<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?

        func set(_ continuation: CheckedContinuation<T, Error>) {
            lock.lock(); defer { lock.unlock() }
            self.continuation = continuation
        }

        func resume(_ result: Result<T, Error>) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(with: result)
        }
    }
}
