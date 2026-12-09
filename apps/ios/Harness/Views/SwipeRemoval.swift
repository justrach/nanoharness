// Swipe actions that take their row out of a List: Archive in Project detail,
// Archive and Wake up on the Asleep shelf, Hide and Unarchive on the Archived
// shelf (#451, #452, #453; Home's own Archive is #425).
//
// A swipe action fires while List is still closing the swipe. Run the list
// change inside a resort animation as well and the two transitions fight: the
// outgoing row slides back over the row moving up into its slot, or lingers
// beside the copy that appeared in another section. So the change always runs
// with no animation of its own (`perform`).
//
// The destructive role lets List animate the row's exit natively, but only
// suits one kind of exit (`role(for:)`):
// - With it, List slides the row out as soon as the action fires, before the
//   action has run. An action that can decline (a guard that returns early)
//   would leave its row in the data while List has already taken it off screen.
// - When the row reappears in a section above it in the same List (Wake up,
//   Unarchive), the native exit and the instant insertion above disagree, and
//   the rows below stay drawn under the new row after the list settles.
// Those exits take no role: the row is replaced in one frame, with nothing
// drawn over anything.

import SwiftUI

enum SwipeRemoval {
    /// Where a swipe action's row goes.
    enum Exit: Equatable {
        /// Always off this part of the list, and nowhere above it.
        case leaves
        /// Always off this shelf, into a section above it in the same List.
        case movesUp
        /// The action can decline, or the row can stay listed.
        case mayStay
    }

    /// The role for a swipe action: destructive only for a row that always
    /// leaves and doesn't reappear above.
    static func role(for exit: Exit) -> ButtonRole? {
        exit == .leaves ? .destructive : nil
    }

    /// Apply a swipe action's change to the list without an animation of its
    /// own, leaving the row's exit to the swipe.
    static func perform(_ change: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}
