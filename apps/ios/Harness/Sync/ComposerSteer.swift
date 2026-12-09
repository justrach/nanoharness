// The composer's Steer, from the phone's side (#432).
//
// A steered message is queued like any follow-up, then promoted by its row
// id through `SteerQueuedMessageNow` (`QueueAction.steer`, #449), as the
// desktop's `app_queue.steer` does. The host never interrupts for it: an
// agent that can't steer, or a row it can't take, stays queued.

import Foundation
import Loro

extension SessionStore {
    /// Ask the host to steer the row the composer just queued into the
    /// running turn. Nil when nothing was asked: the row isn't in the queue,
    /// or a steer for it is already on its way (a second tap).
    /// `call` stands in for the relay in tests, as in `performQueueAction`.
    @discardableResult
    func steerComposerRow(id: String,
                          call: ((String, [String: String]) async throws -> QueueActionReply)? = nil)
        async -> ComposerSteerOutcome? {
        guard let row = queue.first(where: { $0.id == id }),
              !queueActionsPending.contains(id),
              QueueAction.steer.canApply(to: row) else { return nil }
        queueActionsPending.insert(id)
        queueActionError = nil
        defer { queueActionsPending.remove(id) }
        let action = QueueAction.steer
        let params = ["chatId": chatId, "id": id]
        var acknowledged: Bool?
        do {
            let reply: QueueActionReply
            if let call {
                reply = try await call(action.method, params)
            } else {
                guard let relay = hostRelayClient() else { throw RelayError.hostOffline }
                reply = try await relay.call(method: action.method, params: params)
            }
            acknowledged = reply.acknowledged(action)
        } catch {
            // Refused with an error (the agent can't steer after all) or not
            // reached: either way the host didn't take it.
            roomLog.warning("composer steer failed for \(id, privacy: .public): \(describeTransportError(error), privacy: .public)")
            acknowledged = nil
        }
        let outcome = MessageQueue.composerSteerOutcome(
            acknowledged: acknowledged, rowStillQueued: queue.contains { $0.id == id })
        queueActionError = MessageQueue.composerSteerNotice(outcome)
        if outcome == .keptQueued { kickRoom() }
        return outcome
    }

    /// The composer's steer for a row it has just written. The row reaches the
    /// host through the chat room and the steer through the relay, so the
    /// steer can arrive first; the host answers `sent: false` for a row it
    /// hasn't seen. While the row is still queued and ungated here, ask again
    /// after each of `retryDelays`. `call` stands in for the relay in tests.
    @discardableResult
    func steerJustQueuedRow(id: String,
                            retryDelays: [Duration] = [.milliseconds(300), .milliseconds(700), .milliseconds(1_500)],
                            call: ((String, [String: String]) async throws -> QueueActionReply)? = nil)
        async -> ComposerSteerOutcome? {
        await steerComposerRow(id: id) { [weak self] method, params in
            var delays = retryDelays[...]
            while true {
                guard let self else { throw RelayError.hostOffline }
                let reply: QueueActionReply
                if let call {
                    reply = try await call(method, params)
                } else {
                    guard let relay = self.hostRelayClient() else { throw RelayError.hostOffline }
                    reply = try await relay.call(method: method, params: params)
                }
                guard reply.acknowledged(.steer) != true, let delay = delays.popFirst(),
                      self.queue.contains(where: { $0.id == id && $0.deliveryGate == nil })
                else { return reply }
                try await Task.sleep(for: delay)
            }
        }
    }

    /// Demo only (`-demo-queue-release-fails`): stand in for the host's
    /// delivery gate on a local row, set while a protected edit holds it and
    /// cleared when it is released. A real host writes this itself.
    func demoSetQueuedEditGate(id: String, held: Bool) {
        let list = doc.getMovableList(id: "queue")
        guard let index = (0..<Int(list.len())).first(where: { i in
            list.get(index: UInt32(i))?.asLoroMap()?.get(key: "id")?.asValue()?.stringValue == id
        }), let row = list.get(index: UInt32(index))?.asLoroMap() else { return }
        do {
            if held {
                try row.insert(key: "deliveryGate", v: LoroValue.fromJSON([
                    "kind": "editing", "ownerDeviceId": deviceId, "expiresAtMs": Int64.max,
                ] as [String: Any]))
            } else {
                try row.delete(key: "deliveryGate")
            }
            doc.commit()
        } catch {
            return
        }
        refreshQueue()
    }
}
