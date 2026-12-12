// What the composer keeps about a chat's queue beyond its own view: leaving a
// chat and coming back rebuilds `ComposerView`, and neither of these may be
// forgotten on the way.

import Foundation
import Observation

@MainActor @Observable
final class ComposerQueueMemory {
    static let shared = ComposerQueueMemory()

    /// Per chat: a lease a closed Attachments editor couldn't confirm it gave
    /// back (#438), kept for Retry release and for reopening the editor.
    var leaseReleases: [String: QueueLeaseReleaseState] = [:]

    /// Per chat, host and agent (`ComposerView.steeringKey`): whether the
    /// host's live catalog said the agent takes a prompt at a step boundary
    /// (#432). Asked once when a turn starts, so the composer knows whether
    /// Steer can steer before anything is queued, without a call per keystroke.
    var agentSteers: [String: Bool] = [:]
}
