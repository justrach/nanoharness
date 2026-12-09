// The pending-message queue on a session doc (crates/doc/src/queue.rs).
//
// Anything typed mid-turn waits here — on the doc, so the Mac shows the same
// queue this phone does and either can reorder it. The host is the only one
// that takes from it; every device may add, retype, move and drop rows.

import Foundation

/// One unsent message waiting its turn.
struct QueuedMessage: Identifiable, Equatable, Sendable {
    let id: String
    /// What the user typed. Never empty — emptying it deletes the row.
    var text: String
    /// Committed upload paths, staged when the row was queued.
    var attachments: [String] = []
    /// Device that queued it.
    var issuedBy: String = ""
    /// Epoch millis.
    var issuedAt: Int64 = 0
    /// Epoch millis of the last text edit, when there has been one.
    var editedAt: Int64?
    /// When true, the host must wait for the current turn to end instead of
    /// opportunistically steering this row into it.
    var holdForTurnEnd: Bool = false
    /// Host-authoritative barrier while this row is being edited or needs
    /// review after an interrupted edit.
    var deliveryGate: QueueDeliveryGate? = nil
}

enum QueueDeliveryGate: Equatable, Sendable {
    case editing(ownerDeviceId: String, expiresAtMs: Int64)
    case reviewRequired(ownerDeviceId: String)
}

struct QueueEditLease: Equatable, Sendable {
    let rowId: String
    let leaseId: String
    let text: String
    let baseTextHash: String
    let expiresAtMs: Int64
    /// The row's attachment paths as the host leased them; nil from a host
    /// that doesn't report them.
    var attachments: [String]? = nil
}

enum QueueEditStartResult: Sendable {
    case acquired(QueueEditLease)
    case locked
    case missing
    case unavailable
}

enum QueueEditFinishResult: Sendable {
    case finished
    case conflict
    case missing
    case lost
    case unavailable
}

struct QueueComposerEdit {
    let lease: QueueEditLease
    let originalDraft: String
    let hasAttachments: Bool
    /// The row's images when the edit began.
    var rowAttachments: [String] = []
    /// The draft's own images, set aside like its text while the row is
    /// retyped, so images attached now belong to the queued message.
    var originalImages: [StagedAttachment] = []
    private(set) var terminal = false

    mutating func receive(_ result: QueueEditFinishResult) {
        switch result {
        case .missing, .lost: terminal = true
        case .finished, .conflict, .unavailable: break
        }
    }

    func textToCommit(_ text: String, addingImages: Bool = false) -> String? {
        guard let edited = MessageQueue.editedText(text, hasAttachments: hasAttachments || addingImages)
        else { return nil }
        return edited + (AppshotContext.suffix(lease.text) ?? "")
    }

    /// The row's attachment list to commit: nil leaves the row's images as
    /// they are; images attached in the composer go after them.
    func attachmentsToCommit(uploaded: [String]) -> [String]? {
        uploaded.isEmpty ? nil : rowAttachments + uploaded
    }
}

enum MessageQueue {
    static func editedText(_ text: String, hasAttachments: Bool) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return hasAttachments ? attachmentOnlyText : nil
    }

    /// Queue text is user-editable and must not expose the attachment transport
    /// trailer. Strip it only for legacy rows whose parsed paths exactly match
    /// the separate attachments field.
    static func visibleText(_ text: String, attachments: [String]) -> String {
        let visible = AppshotContext.visibleText(text)
        guard !attachments.isEmpty else { return visible }
        let parsed = parseUserMessageImages(text)
        guard parsed.attachments.map(\.path) == attachments else { return visible.isEmpty ? attachmentOnlyText : visible }
        return parsed.text.isEmpty ? attachmentOnlyText : parsed.text
    }

    /// The panel header's aside. Nil when nothing waits.
    static func label(_ count: Int) -> String? {
        switch count {
        case ..<1: return nil
        case 1: return "1 queued"
        default: return "\(count) queued"
        }
    }

    /// One line of a queued message: the newlines that make it a paragraph in
    /// the composer make it three rows here, and a row is one line tall.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Where the row at `from` lands when moved one slot in `direction`
    /// (-1 up, +1 down), or nil when it is already at that end.
    static func neighbour(of from: Int, direction: Int, count: Int) -> Int? {
        let to = from + direction
        guard from >= 0, from < count, to >= 0, to < count else { return nil }
        return to
    }

    /// Follow-ups steer into the active turn by default on Codex and GPT-6.0+
    /// models (`app_queue.zig` `defaultSteersNow`, #787).
    static func defaultSteersNow(harness: String?, model: String?) -> Bool {
        let h = (harness ?? "").lowercased()
        if h == "codex" { return true }
        let m = (model ?? "").lowercased()
        for prefix in ["gpt-6", "gpt-7", "gpt-8", "gpt-9"] {
            if m.contains(prefix) { return true }
        }
        return false
    }
}

enum QueueAction: Equatable {
    case steer, sendNow, remove
    var method: String {
        switch self {
        case .steer: return "SteerQueuedMessageNow"
        case .sendNow: return "SendQueuedMessageNow"
        case .remove: return "RemoveQueuedMessage"
        }
    }
    var label: String {
        switch self {
        case .steer: return "Steer into the active turn"
        case .sendNow: return "Send now"
        case .remove: return "Remove"
        }
    }

    func canApply(to item: QueuedMessage) -> Bool {
        if self == .remove { return true }
        guard item.deliveryGate == nil else { return false }
        return self != .steer || item.attachments.isEmpty
    }
}

struct QueueActionReply: Decodable {
    var sent: Bool?
    var removed: Bool?
    func acknowledged(_ action: QueueAction) -> Bool {
        (action == .remove ? removed : sent) == true
    }
}

extension MessageQueue {
    static func canSteer(_ item: QueuedMessage, supportsActions: Bool,
                         supportsSteering: Bool, pending: Bool) -> Bool {
        supportsActions && supportsSteering && !pending && QueueAction.steer.canApply(to: item)
    }

    static func primaryAction(for item: QueuedMessage,
                              supportsActions: Bool, pending: Bool) -> QueueAction? {
        guard supportsActions, !pending, QueueAction.sendNow.canApply(to: item) else { return nil }
        return .sendNow
    }
}

// MARK: - Composer delivery (#432)
//
// What the composer's send does while a turn may be running. Steering reuses
// the queue row's rule (`MessageQueue.canSteer`, #449) on the draft as if it
// were a row, and the row's host action (`QueueAction.steer`): the composer
// queues the message, then asks the host to steer that row. Nothing here
// ever stops the running response.

/// What the composer's send button does with a message.
enum ComposerDeliveryAction: String, Equatable, Sendable {
    /// No turn is running: the message starts one.
    case send
    /// Queue the message, then ask the host to steer that row into the
    /// running turn (`QueueAction.steer`).
    case steer
    /// Queue the message for when the running turn ends.
    case queue
}

/// Why a message the user chose to steer will wait instead.
enum ComposerSteerBlock: String, Equatable, Sendable {
    /// Steering takes text only.
    case attachments
    /// The queue relay host doesn't advertise `message-queue-actions-v1`.
    case hostOutdated
    /// The queue relay host is offline.
    case hostOffline
    /// The chat's agent doesn't take a prompt at a step boundary (or the
    /// live catalog hasn't said that it does).
    case agent
}

struct ComposerDelivery: Equatable, Sendable {
    var action: ComposerDeliveryAction
    /// Set only when Steer was chosen and the message will wait instead.
    var steerBlock: ComposerSteerBlock?
    /// The Steer / Queue chip's word: what a follow-up does now.
    var chipLabel: String
    /// The send button's accessibility label.
    var accessibilityLabel: String
    /// Shown above the composer when Steer was chosen but the message waits.
    var notice: String?
}

/// What happened to a message the composer asked the host to steer.
enum ComposerSteerOutcome: String, Equatable, Sendable {
    /// The host took it: the running turn reads it at its next step, or, if
    /// that turn had just ended, it starts the next one with the same id.
    case steered
    /// The host's queue had already delivered it as the next turn.
    case delivered
    /// The host refused it or couldn't be reached: it waits in the queue.
    case keptQueued
}

extension MessageQueue {
    /// The composer's delivery for a message, from what the phone knows.
    /// `holdForTurnEnd` is the user's Queue choice (the chip, or the model's
    /// default when it was never tapped).
    static func composerDelivery(turnRunning: Bool, hasAttachments: Bool,
                                 hostSupportsActions: Bool, hostOnline: Bool,
                                 agentSteers: Bool, holdForTurnEnd: Bool) -> ComposerDelivery {
        // The draft as the row it would become: #449's row rule decides.
        let draft = QueuedMessage(id: "draft", text: "draft",
                                  attachments: hasAttachments ? ["draft"] : [])
        let steers = !holdForTurnEnd && canSteer(draft, supportsActions: hostSupportsActions,
                                                 supportsSteering: hostOnline && agentSteers,
                                                 pending: false)
        let chip = steers ? "Steer" : "Queue"
        guard turnRunning else {
            return ComposerDelivery(action: .send, steerBlock: nil, chipLabel: chip,
                                    accessibilityLabel: "Send message", notice: nil)
        }
        if steers {
            return ComposerDelivery(action: .steer, steerBlock: nil, chipLabel: chip,
                                    accessibilityLabel: "Steer message", notice: nil)
        }
        // Queue was chosen: waiting is what the user asked for.
        let block: ComposerSteerBlock? = holdForTurnEnd ? nil
            : hasAttachments ? .attachments
            : !hostSupportsActions ? .hostOutdated
            : !hostOnline ? .hostOffline
            : .agent
        return ComposerDelivery(action: .queue, steerBlock: block, chipLabel: chip,
                                accessibilityLabel: "Queue message",
                                notice: block.map(composerSteerBlockNotice))
    }

    /// Why a chosen Steer waits, in the composer's words.
    static func composerSteerBlockNotice(_ block: ComposerSteerBlock) -> String {
        switch block {
        case .attachments:
            return "Steer takes text only, so this message will wait for the turn to end."
        case .hostOutdated:
            return "Update the chat host to steer. This message will wait for the turn to end."
        case .hostOffline:
            return "The chat host is offline, so this message will wait for the turn to end."
        case .agent:
            return "This agent can’t take a message mid-turn, so this one will wait for the turn to end."
        }
    }

    /// Reads the host's answer to the composer's steer. `acknowledged` is
    /// nil when the call failed (refused with an error, or unreachable);
    /// `rowStillQueued` is whether the row is still in this phone's queue.
    static func composerSteerOutcome(acknowledged: Bool?, rowStillQueued: Bool) -> ComposerSteerOutcome {
        if acknowledged == true { return .steered }
        // Not taken as a steer: if the row left the queue, the host's drain
        // already sent it as the next turn.
        return rowStillQueued ? .keptQueued : .delivered
    }

    /// What the composer says after a steer; nil when nothing needs saying.
    static func composerSteerNotice(_ outcome: ComposerSteerOutcome) -> String? {
        switch outcome {
        case .steered, .delivered: return nil
        case .keptQueued: return "The host didn’t take the steer. Your message is queued for when the turn ends."
        }
    }
}

// MARK: - Releasing a closed editor's lease (#438)

/// The row's protection after the Attachments editor closed and tried to
/// give its lease back.
enum QueueLeaseRow: String, Equatable, Sendable {
    /// The host confirmed the release; the row is free.
    case released
    /// The host still holds the row for this phone's lease.
    case held
    /// The row is gone.
    case gone
    /// The lease is no longer this phone's; the host's gate says what the
    /// row is now (another editor, or review).
    case hostDecides
}

struct QueueLeaseReleaseOutcome: Equatable, Sendable {
    var row: QueueLeaseRow
    var notice: String?
    var offersRetry: Bool
}

extension MessageQueue {
    /// Reads the host's answer to `FinishQueuedMessageEdit(cancel)` sent when
    /// the Attachments editor closed without saving.
    static func leaseRelease(_ result: QueueEditFinishResult) -> QueueLeaseReleaseOutcome {
        switch result {
        case .finished:
            return QueueLeaseReleaseOutcome(row: .released, notice: nil, offersRetry: false)
        case .unavailable:
            // No answer: the host may still hold the row for this phone until
            // the lease expires into review.
            return QueueLeaseReleaseOutcome(
                row: .held,
                notice: "The chat host didn’t confirm it let the queued message go. Retry, or it will need review before it sends.",
                offersRetry: true)
        case .conflict:
            return QueueLeaseReleaseOutcome(
                row: .held,
                notice: "The chat host didn’t release the queued message. Retry, or review it in the queue.",
                offersRetry: true)
        case .lost:
            return QueueLeaseReleaseOutcome(
                row: .hostDecides,
                notice: "Edit protection changed on the chat host. Check the message in the queue.",
                offersRetry: false)
        case .missing:
            return QueueLeaseReleaseOutcome(row: .gone, notice: "That queued message is no longer available.",
                                            offersRetry: false)
        }
    }

    /// The status a queue row shows in place of its text; nil shows the text.
    static func rowStatus(_ item: QueuedMessage, editingHere: Bool, pending: Bool,
                          releaseUnconfirmed: Bool) -> String? {
        if pending { return "Updating…" }
        if editingHere { return "Editing below" }
        switch item.deliveryGate {
        case .editing(let owner, _):
            // The host still holds it for the lease this phone couldn't give back.
            return releaseUnconfirmed ? "Release not confirmed" : "Editing on \(owner)"
        case .reviewRequired:
            return "Needs review"
        case nil:
            return nil
        }
    }
}

/// A lease a closed Attachments editor couldn't confirm it gave back: kept
/// so the release can be retried, the editor reopened on it, and the row
/// shown as the host holds it.
struct QueueLeaseReleaseState: Equatable, Sendable {
    /// The lease the host may still hold for this phone.
    private(set) var lease: QueueEditLease?
    private(set) var notice: String?
    var offersRetry: Bool { lease != nil }

    init() {}

    /// Record the host's answer to a release (the first on close, or a retry).
    mutating func record(_ result: QueueEditFinishResult, releasing lease: QueueEditLease) {
        let outcome = MessageQueue.leaseRelease(result)
        if outcome.row == .held {
            self.lease = lease
            notice = outcome.notice
            return
        }
        // An answer about another lease leaves the one kept here alone.
        if let kept = self.lease, kept.leaseId != lease.leaseId { return }
        self.lease = nil
        notice = outcome.notice
    }

    /// The lease to reopen the Attachments editor on for `rowId`, instead of
    /// asking the host for a new one it would refuse while this one holds.
    func lease(toReopen rowId: String) -> QueueEditLease? {
        lease?.rowId == rowId ? lease : nil
    }

    /// Whether `rowId`'s release is still unconfirmed.
    func releaseUnconfirmed(for rowId: String) -> Bool {
        lease?.rowId == rowId
    }

    /// Follow the host's projection: keep the lease only while the row is
    /// still held for this device (editing or review); drop it when the
    /// row is gone, free, or held for another device.
    mutating func reconcile(with queue: [QueuedMessage], ownDeviceId: String) {
        guard let kept = lease else { return }
        let heldHere: Bool = {
            switch queue.first(where: { $0.id == kept.rowId })?.deliveryGate {
            case .editing(let owner, _): return owner == ownDeviceId
            case .reviewRequired(let owner): return owner == ownDeviceId
            case nil: return false
            }
        }()
        guard !heldHere else { return }
        lease = nil
        notice = nil
    }

    /// The editor reopened on the kept lease: it is the editor's again, and
    /// its close or save answers for it.
    mutating func take(_ taken: QueueEditLease) {
        guard lease?.leaseId == taken.leaseId else { return }
        lease = nil
        notice = nil
    }

    /// Drop a notice that offers nothing to retry, once the user moves on.
    mutating func clearNotice() {
        guard lease == nil else { return }
        notice = nil
    }
}
