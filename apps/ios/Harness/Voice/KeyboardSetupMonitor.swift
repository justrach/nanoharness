import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class KeyboardSetupMonitor {
    static let shared = KeyboardSetupMonitor()

    private(set) var isKeyboardEnabled = false
    private(set) var hasObservedFullAccess = false
    private(set) var isWarmSessionActive = false
    private(set) var lastSeenAt: TimeInterval = 0

    func refresh() {
        let baseBundleId = Bundle.main.bundleIdentifier ?? "harness.codegraff.ios"
        let keyboardBundleId = "\(baseBundleId).keyboard"
        isKeyboardEnabled = UITextInputMode.activeInputModes.contains { mode in
            guard let id = mode.value(forKey: "identifier") as? String else { return false }
            return id == keyboardBundleId || id.hasPrefix("\(baseBundleId).keyboard")
        }
        let bridge = KeyboardBridge.shared
        hasObservedFullAccess = bridge.lastObservedFullAccess
        isWarmSessionActive = bridge.isWarmActive()
        lastSeenAt = bridge.lastKeyboardSeenAt
    }

    func openSystemKeyboardSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
