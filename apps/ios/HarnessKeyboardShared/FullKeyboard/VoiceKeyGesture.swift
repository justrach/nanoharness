import CoreGraphics
import Foundation

/// State machine for the voice key (and push-to-talk):
/// - Tap -> `.tap`
/// - Still hold for `holdDuration` (0.35 s) -> `.hold`, then lift -> `.release`
/// - Slide > `slop` (10 pt) -> `.openMenu`, drag -> `.dragMenu`, lift -> `.releaseMenu`
/// - Cancelled before committing -> `.abandon`
nonisolated struct VoiceKeyGesture: Equatable, Sendable {
    static let holdDuration: TimeInterval = 0.35
    static let slop: CGFloat = 10

    enum State: Equatable, Sendable {
        case idle
        case pressing
        case menu
        case fired
    }

    enum Output: Equatable, Sendable {
        case ignored
        case tap
        case hold
        case openMenu
        case dragMenu
        case releaseMenu
        case release
        case abandon
    }

    private(set) var state: State = .idle
    private var origin: CGPoint = .zero

    mutating func touchDown(at point: CGPoint) {
        state = .pressing
        origin = point
    }

    mutating func touchMoved(to point: CGPoint) -> Output {
        switch state {
        case .pressing:
            guard hypot(point.x - origin.x, point.y - origin.y) > Self.slop else { return .ignored }
            state = .menu
            return .openMenu
        case .menu:
            return .dragMenu
        case .idle, .fired:
            return .ignored
        }
    }

    mutating func holdElapsed() -> Output {
        guard state == .pressing else { return .ignored }
        state = .fired
        return .hold
    }

    mutating func touchUp() -> Output {
        let output: Output = switch state {
        case .menu: .releaseMenu
        case .pressing: .tap
        case .fired: .release
        case .idle: .ignored
        }
        state = .idle
        return output
    }

    @discardableResult
    mutating func cancel() -> Output {
        let output: Output = state == .pressing ? .abandon : .ignored
        state = .idle
        return output
    }
}
