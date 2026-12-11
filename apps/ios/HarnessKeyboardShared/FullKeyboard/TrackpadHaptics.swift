// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import UIKit

enum TrackpadHapticKind: Equatable, Sendable {
    case latch
    case characterStep
    case boundary
    case wallStop
}

@MainActor
final class TrackpadHapticFeedback {
    static let latchIntensity: CGFloat = 0.65
    static let wallStopIntensity: CGFloat = 0.40

    private var impactGenerator: UIImpactFeedbackGenerator?
    private let selectionGenerator = UISelectionFeedbackGenerator()

    var allowsHaptics: () -> Bool = { true }

    func trigger(_ kind: TrackpadHapticKind) {
        guard allowsHaptics() else { return }
        switch kind {
        case .latch:
            let impact = impactGenerator ?? UIImpactFeedbackGenerator(style: .rigid)
            impactGenerator = impact
            impact.impactOccurred(intensity: Self.latchIntensity)
            impact.prepare()
            selectionGenerator.prepare()
        case .characterStep, .boundary:
            selectionGenerator.selectionChanged()
            selectionGenerator.prepare()
        case .wallStop:
            let impact = impactGenerator ?? UIImpactFeedbackGenerator(style: .rigid)
            impactGenerator = impact
            impact.impactOccurred(intensity: Self.wallStopIntensity)
            impact.prepare()
        }
    }

    func tearDown() {
        impactGenerator = nil
    }
}
