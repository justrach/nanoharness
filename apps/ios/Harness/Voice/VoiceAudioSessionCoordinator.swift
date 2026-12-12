import AVFoundation
import Foundation

/// Serializes `AVAudioSession` activation and delayed deactivation so rapid
/// dictation/voice restarts never race an older take's `setActive(false)`.
final class VoiceAudioSessionCoordinator: @unchecked Sendable {
    static let shared = VoiceAudioSessionCoordinator()

    private let queue = DispatchQueue(label: "harness.voice.audio-session", qos: .userInitiated)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var active = false
    private let activateImpl: (AVAudioSession.Mode) throws -> Void
    private let deactivateImpl: () -> Void

    init(
        activateHandler: @escaping (AVAudioSession.Mode) throws -> Void = VoiceAudioSessionCoordinator.defaultActivate,
        deactivateHandler: @escaping () -> Void = VoiceAudioSessionCoordinator.defaultDeactivate
    ) {
        self.activateImpl = activateHandler
        self.deactivateImpl = deactivateHandler
    }

    @discardableResult
    func activate(mode: AVAudioSession.Mode) throws -> UInt64 {
        let token: UInt64 = lock.withLock {
            generation &+= 1
            return generation
        }
        try queue.sync {
            try activateImpl(mode)
            lock.withLock {
                if generation == token {
                    active = true
                }
            }
        }
        return token
    }

    func deactivateAsync(token: UInt64?) {
        guard let token else { return }
        let shouldSchedule = lock.withLock {
            token == generation && active
        }
        guard shouldSchedule else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let stillCurrent = self.lock.withLock {
                guard self.generation == token, self.active else { return false }
                self.active = false
                return true
            }
            guard stillCurrent else { return }
            self.deactivateImpl()
        }
    }

    func waitForPendingWorkForTesting() {
        queue.sync {}
    }

    private static func defaultActivate(mode: AVAudioSession.Mode) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: mode,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
        )
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    private static func defaultDeactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
