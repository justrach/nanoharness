// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import CoreGraphics
import Foundation

/// Converts spacebar long-press finger slides into crisp character-offset cursor moves with
/// velocity gain and wall-stop / step haptic feedback.
@MainActor
final class TrackpadCursorController {
    struct StepResult: Equatable, Sendable {
        let characterDelta: Int
        let hitWall: Bool
    }

    static let pointsPerCharacter: CGFloat = 10.5
    static let pointsPerLine: CGFloat = 24.0
    nonisolated static let maxGain: CGFloat = 3.2

    private var lastPoint: CGPoint = .zero
    private var lastTime: TimeInterval = 0
    private var residualX: CGFloat = 0
    private var residualY: CGFloat = 0
    private(set) var isActive = false

    func begin(at point: CGPoint, time: TimeInterval) {
        isActive = true
        lastPoint = point
        lastTime = time
        residualX = 0
        residualY = 0
    }

    func end() {
        isActive = false
        residualX = 0
        residualY = 0
    }

    func advance(
        to point: CGPoint,
        time: TimeInterval,
        beforeCursor: String?,
        afterCursor: String?
    ) -> StepResult {
        guard isActive else { return StepResult(characterDelta: 0, hitWall: false) }
        let dt = max(1.0 / 120.0, time - lastTime)
        let dx = point.x - lastPoint.x
        let dy = point.y - lastPoint.y
        lastPoint = point
        lastTime = time

        let speed = hypot(dx, dy) / dt
        let gain = Self.gain(forSpeed: speed)

        residualX += dx * gain
        residualY += dy * gain

        var totalDelta = 0
        let horizontalSteps = Int((residualX / Self.pointsPerCharacter).rounded(.towardZero))
        if horizontalSteps != 0 {
            residualX -= CGFloat(horizontalSteps) * Self.pointsPerCharacter
            totalDelta += horizontalSteps
        }

        // Handle vertical sweeps across multi-line fields when vertical motion dominates.
        if abs(residualY) >= Self.pointsPerLine {
            let lineSteps = Int((residualY / Self.pointsPerLine).rounded(.towardZero))
            if lineSteps != 0 {
                residualY -= CGFloat(lineSteps) * Self.pointsPerLine
                totalDelta += Self.verticalLineOffset(lines: lineSteps, before: beforeCursor ?? "", after: afterCursor ?? "")
            }
        }

        guard totalDelta != 0 else {
            return StepResult(characterDelta: 0, hitWall: false)
        }

        let beforeLen = beforeCursor?.utf16.count ?? Int.max
        let afterLen = afterCursor?.utf16.count ?? Int.max
        if totalDelta < 0 && beforeLen == 0 {
            residualX = 0
            residualY = 0
            return StepResult(characterDelta: 0, hitWall: true)
        }
        if totalDelta > 0 && afterLen == 0 {
            residualX = 0
            residualY = 0
            return StepResult(characterDelta: 0, hitWall: true)
        }

        let clampedDelta: Int
        if totalDelta < 0 {
            clampedDelta = -min(-totalDelta, max(1, beforeLen))
        } else {
            clampedDelta = min(totalDelta, max(1, afterLen))
        }
        let hitWall = (totalDelta < 0 && -totalDelta > beforeLen) || (totalDelta > 0 && totalDelta > afterLen)
        if hitWall {
            residualX = 0
            residualY = 0
        }
        return StepResult(characterDelta: clampedDelta, hitWall: hitWall)
    }

    nonisolated static func gain(forSpeed speed: CGFloat) -> CGFloat {
        if speed <= 40 { return 1.0 }
        if speed <= 900 { return 1.0 + (speed - 40) / 860.0 }
        return min(maxGain, 2.0 + (speed - 900) / 1500.0)
    }

    private static func verticalLineOffset(lines: Int, before: String, after: String) -> Int {
        guard lines != 0 else { return 0 }
        if lines < 0 {
            let split = before.split(separator: "\n", omittingEmptySubsequences: false)
            guard split.count > 1 else { return -before.utf16.count }
            let targetIdx = max(0, split.count - 1 + lines)
            let curCol = split.last?.count ?? 0
            let targetLine = split[targetIdx]
            let targetCol = min(curCol, targetLine.count)
            var offset = -curCol - 1
            if targetIdx + 1 < split.count - 1 {
                for idx in (targetIdx + 1)..<(split.count - 1) {
                    offset -= split[idx].count + 1
                }
            }
            offset -= (targetLine.count - targetCol)
            return offset
        } else {
            let afterLines = after.split(separator: "\n", omittingEmptySubsequences: false)
            guard afterLines.count > 1 else { return after.utf16.count }
            let curLineStart = before.split(separator: "\n", omittingEmptySubsequences: false).last?.count ?? 0
            let steps = min(lines, afterLines.count - 1)
            var offset = afterLines[0].count + 1
            for idx in 1..<steps {
                offset += afterLines[idx].count + 1
            }
            offset += min(curLineStart, afterLines[steps].count)
            return offset
        }
    }
}
