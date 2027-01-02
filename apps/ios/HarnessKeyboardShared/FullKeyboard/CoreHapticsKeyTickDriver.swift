// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import CoreHaptics
import Foundation
import UIKit

/// Key-tap haptic driver backed by Core Haptics (`CHHapticEngine`) with automatic
/// fallback to a prepared `UIImpactFeedbackGenerator` when hardware Core Haptics is
/// unavailable or interrupted.
@MainActor
final class CoreHapticsKeyTickDriver {
    struct Profile: Equatable, Sendable {
        let intensity: Float
        let sharpness: Float
    }

    static func profile(for strength: KeyHapticStrength) -> Profile? {
        switch strength {
        case .off:
            return nil
        case .light:
            return Profile(intensity: 0.45, sharpness: 0.85)
        case .medium:
            return Profile(intensity: 0.75, sharpness: 0.85)
        case .strong:
            return Profile(intensity: 1.0, sharpness: 0.65)
        }
    }

    private static let failureCooldown: TimeInterval = 0.5

    private let supportsHaptics: Bool
    private var engine: CHHapticEngine?
    private var players: [KeyHapticStrength: CHHapticPatternPlayer] = [:]
    private var fallbackGenerator: UIImpactFeedbackGenerator?
    private var needsStart = true
    private var needsRebuild = false
    private var lastFailureAt: TimeInterval = -.infinity
    private(set) var testingFallbackCreateCount = 0
    private(set) var testingFallbackTickCount = 0

    var hasPreparedFallback: Bool { fallbackGenerator != nil }

    init(supportsHaptics: Bool = CHHapticEngine.capabilitiesForHardware().supportsHaptics) {
        self.supportsHaptics = supportsHaptics
    }

    var hasActiveEngine: Bool {
        engine != nil
    }

    func prepare() {
        if !supportsHaptics {
            if fallbackGenerator == nil {
                testingFallbackCreateCount += 1
                fallbackGenerator = UIImpactFeedbackGenerator(style: .light)
            }
            fallbackGenerator?.prepare()
            return
        }
        guard ensureReady(), needsStart, let engine else { return }
        needsStart = false
        engine.start { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.needsStart = true
                }
            }
        }
    }

    func tick(strength: KeyHapticStrength) {
        guard let profile = Self.profile(for: strength) else { return }
        guard supportsHaptics else {
            playFallback(intensity: CGFloat(profile.intensity))
            return
        }

        if playIfReady(strength: strength) { return }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastFailureAt >= Self.failureCooldown {
            tearDown()
            if playIfReady(strength: strength) {
                return
            }
            lastFailureAt = now
            tearDown()
        }
        playFallback(intensity: CGFloat(profile.intensity))
    }

    func tearDown() {
        players.removeAll()
        engine?.stop(completionHandler: nil)
        engine = nil
        fallbackGenerator = nil
        needsStart = true
        needsRebuild = false
    }

    private func playFallback(intensity: CGFloat) {
        let gen: UIImpactFeedbackGenerator
        if let existing = fallbackGenerator {
            gen = existing
        } else {
            testingFallbackCreateCount += 1
            gen = UIImpactFeedbackGenerator(style: .rigid)
            fallbackGenerator = gen
        }
        testingFallbackTickCount += 1
        gen.impactOccurred(intensity: intensity)
        gen.prepare()
    }

    private func playIfReady(strength: KeyHapticStrength) -> Bool {
        guard ensureReady(), let engine else { return false }
        if needsStart {
            do {
                try engine.start()
                needsStart = false
            } catch {
                needsStart = true
                return false
            }
        }
        guard let player = players[strength] else { return false }
        do {
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            needsStart = true
            return false
        }
    }

    private func ensureReady() -> Bool {
        guard supportsHaptics else { return false }
        if engine == nil {
            do {
                let created = try CHHapticEngine()
                created.playsHapticsOnly = true
                created.isAutoShutdownEnabled = true
                created.stoppedHandler = { [weak self] _ in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.needsStart = true
                        }
                    }
                }
                created.resetHandler = { [weak self] in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.handleReset()
                        }
                    }
                }
                engine = created
                needsStart = true
                needsRebuild = true
            } catch {
                return false
            }
        }
        if needsRebuild || players.isEmpty {
            buildPlayers()
        }
        return !players.isEmpty
    }

    private func handleReset() {
        needsStart = true
        needsRebuild = true
        players.removeAll()
    }

    private func buildPlayers() {
        guard let engine else { return }
        var rebuilt: [KeyHapticStrength: CHHapticPatternPlayer] = [:]
        for strength in [KeyHapticStrength.light, .medium, .strong] {
            guard let profile = Self.profile(for: strength) else { continue }
            let params = [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: profile.intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: profile.sharpness),
            ]
            let event = CHHapticEvent(eventType: .hapticTransient, parameters: params, relativeTime: 0)
            do {
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                rebuilt[strength] = try engine.makePlayer(with: pattern)
            } catch {
                continue
            }
        }
        players = rebuilt
        needsRebuild = false
    }
}
