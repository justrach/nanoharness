// The composer's Steer, from the phone's side (#432).
//
// A steered message is queued like any follow-up, then promoted by its row
// id through `SteerQueuedMessageNow` (`QueueAction.steer`, #449), as the
// desktop's `app_queue.steer` does. The host never interrupts for it: an
// agent that can't steer, or a row it can't take, stays queued.

import Foundation

extension SessionStore {
    /// Ask the host to steer the row the composer just queued into the
    /// running turn. Nil when nothing was asked: the row isn't in the queue,
    /// or a steer for it is already on its way (a second tap).
    /// `call` stands in for the relay in tests, as in `performQueueAction`.
    @discardableResult
    func steerComposerRow(id: String,
                          call: ((String, [String: String]) async throws -> QueueActionReply)? = nil)
        async -> ComposerSteerOutcome? {
        nil  // STUB (#432)
    }
}
