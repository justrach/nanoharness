// The tap the phone plays when something lands: a dragged slider stepping onto a level, a value meeting a guide,
// an item over a drop target. The same three meanings as nanoui's `haptics.perform`, on the same UIKit generators,
// so the desktop and the phone mean one thing by each. `HapticLanding` says when a drag has landed; this plays it.
//
// UIKit's feedback generators, not Core Haptics: they are the system's own taps, follow the person's System Haptics
// setting with no work here, need no engine to start, stop or reset, and do nothing on a device without a Taptic
// Engine. Settings → Haptic feedback turns these off; it doesn't touch the older taps elsewhere in the app.

import UIKit

@MainActor
enum Haptics {
    enum Meaning: CaseIterable {
        /// Snapped to a guide or a drop target.
        case alignment
        /// A discrete step: a slider's level, a detent.
        case levelChange
        /// Anything else worth a light tap.
        case generic
    }

    /// Which UIKit generator plays a meaning (nanoui docs/haptics.md, iOS row).
    enum Generator: Equatable {
        case impact(UIImpactFeedbackGenerator.FeedbackStyle)
        case selection
    }

    /// Settings → Haptic feedback. Absent means on.
    static let storageKey = "haptics.enabled"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: storageKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: storageKey) }
    }

    static func generator(for meaning: Meaning) -> Generator {
        switch meaning {
        case .alignment: .impact(.rigid)
        case .levelChange: .selection
        case .generic: .impact(.light)
        }
    }

    // Kept, so `prepare` has something to warm and a drag's taps aren't each a cold start.
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let selection = UISelectionFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style: .light)

    /// When a drag begins: wakes the Taptic Engine so the first landing isn't late. Off, it does nothing.
    static func prepare() {
        guard enabled else { return }
        rigid.prepare()
        selection.prepare()
        light.prepare()
    }

    /// Plays `meaning` once. Answers whether it was asked of the hardware: false while switched off.
    @discardableResult
    static func perform(_ meaning: Meaning) -> Bool {
        guard enabled else { return false }
        switch generator(for: meaning) {
        case .impact(.rigid): rigid.impactOccurred()
        case .impact: light.impactOccurred()
        case .selection: selection.selectionChanged()
        }
        return true
    }
}
