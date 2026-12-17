import AVFoundation
import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class KeyboardSetupMonitor {
    static let shared = KeyboardSetupMonitor()

    private(set) var isKeyboardEnabled = false
    private(set) var hasObservedFullAccess = false
    private(set) var isMicrophoneAllowed = false
    private(set) var isWarmSessionActive = false
    private(set) var isKeyboardPresentOnScreen = false
    private(set) var lastSeenAt: TimeInterval = 0

    private let bridge: KeyboardBridge
    @ObservationIgnored nonisolated(unsafe) private var darwinToken: UUID?
    @ObservationIgnored nonisolated(unsafe) private var foregroundObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var inputModeObserver: NSObjectProtocol?

    init(bridge: KeyboardBridge = .shared, observeNotifications: Bool = true) {
        self.bridge = bridge
        refresh()

        guard observeNotifications else { return }

        darwinToken = KeyboardDarwinNotification.observe(KeyboardDarwinNotification.fullAccessChanged) {
            DispatchQueue.main.async {
                KeyboardSetupMonitor.shared.refresh()
            }
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        inputModeObserver = NotificationCenter.default.addObserver(
            forName: UITextInputMode.currentInputModeDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    deinit {
        if let darwinToken {
            KeyboardDarwinNotification.removeObserver(
                name: KeyboardDarwinNotification.fullAccessChanged,
                token: darwinToken
            )
        }
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
        if let inputModeObserver {
            NotificationCenter.default.removeObserver(inputModeObserver)
        }
    }

    var isMicrophoneDenied: Bool {
        AVAudioApplication.shared.recordPermission == .denied
    }

    func stepsLeft(speechReady: Bool) -> Int {
        var count = 0
        if !isMicrophoneAllowed { count += 1 }
        if !isKeyboardEnabled || !hasObservedFullAccess { count += 1 }
        if !speechReady { count += 1 }
        return count
    }

    func isFullyConfigured(speechReady: Bool) -> Bool {
        isMicrophoneAllowed && isKeyboardEnabled && hasObservedFullAccess && speechReady
    }

    func refresh(now: TimeInterval = Date().timeIntervalSince1970) {
        let baseBundleId = Bundle.main.bundleIdentifier ?? "harness.codegraff.ios"
        let keyboardBundleId = "\(baseBundleId).keyboard"

        let fromInputModes = UITextInputMode.activeInputModes.contains { mode in
            guard let id = mode.value(forKey: "identifier") as? String else { return false }
            return id == keyboardBundleId || id.hasPrefix(keyboardBundleId)
        }
        let appleKeyboards = UserDefaults.standard.stringArray(forKey: "AppleKeyboards") ?? []
        let fromDefaults = appleKeyboards.contains { id in
            id == keyboardBundleId || id.hasPrefix(keyboardBundleId)
        }
        isKeyboardEnabled = fromInputModes || fromDefaults

        let micAllowed = AVAudioApplication.shared.recordPermission == .granted
        isMicrophoneAllowed = micAllowed
        if bridge.appMicrophoneAllowed != micAllowed {
            bridge.appMicrophoneAllowed = micAllowed
        }

        hasObservedFullAccess = bridge.lastObservedFullAccess
        isWarmSessionActive = bridge.canStartWarmCapture(now: now)
        isKeyboardPresentOnScreen = bridge.isKeyboardCurrentlyShown(now: now)
        lastSeenAt = bridge.lastKeyboardSeenAt
    }

    func refreshPresence(now: TimeInterval = Date().timeIntervalSince1970) {
        hasObservedFullAccess = bridge.lastObservedFullAccess
        isKeyboardPresentOnScreen = bridge.isKeyboardCurrentlyShown(now: now)
        isWarmSessionActive = bridge.canStartWarmCapture(now: now)
        lastSeenAt = bridge.lastKeyboardSeenAt
    }

    @discardableResult
    func requestMicrophonePermission() async -> Bool {
        let granted = await AVAudioApplication.requestRecordPermission()
        refresh()
        return granted
    }

    func openSystemKeyboardSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
