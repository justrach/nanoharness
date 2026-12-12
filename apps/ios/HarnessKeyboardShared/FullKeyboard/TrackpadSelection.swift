import CoreGraphics
import Foundation
import UIKit

nonisolated enum TrackpadSelectionAction: Equatable, Sendable {
    case copy
    case cut
    case delete
    case cancel
}

nonisolated struct TrackpadSelectionPresentation: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case selecting
        case actions
    }

    var phase: Phase
    var before: String
    var selected: String
    var after: String

    var hasSelection: Bool { !selected.isEmpty }
}

/// Manages a two-thumb selection range while the spacebar trackpad is active, letting
/// each thumb slide one endpoint and presenting Copy / Cut / Delete / Cancel actions on lift.
@MainActor
final class TrackpadSelectionSession {
    enum Role: Hashable {
        case left
        case right
    }

    private struct ThumbTracker {
        var index: Int
        var lastPoint: CGPoint
        var lastTime: TimeInterval
        var residualX: CGFloat = 0
        var residualY: CGFloat = 0
    }

    static let pointsPerCharacter: CGFloat = 10.5
    static let pointsPerLine: CGFloat = 24.0

    let beforeCursorAnchor: String
    let afterCursorAnchor: String
    let text: [Character]
    let utf16Offsets: [Int]
    let anchorIndex: Int

    private(set) var phase: TrackpadSelectionPresentation.Phase = .selecting
    private var touchRoles: [Int: Role] = [:]
    private var activeTouchIDs: Set<Int> = []
    private var left: ThumbTracker
    private var right: ThumbTracker

    init(
        beforeCursor: String,
        afterCursor: String,
        primaryTouchID: Int,
        primaryPoint: CGPoint,
        secondaryTouchID: Int,
        secondaryPoint: CGPoint,
        time: TimeInterval
    ) {
        self.beforeCursorAnchor = beforeCursor
        self.afterCursorAnchor = afterCursor
        let full = Array(beforeCursor + afterCursor)
        self.text = full

        var offsets: [Int] = []
        offsets.reserveCapacity(full.count + 1)
        var running = 0
        offsets.append(0)
        for ch in full {
            running += ch.utf16.count
            offsets.append(running)
        }
        self.utf16Offsets = offsets
        self.anchorIndex = beforeCursor.count

        let primaryIsLeft = primaryPoint.x <= secondaryPoint.x
        let leftTouchID = primaryIsLeft ? primaryTouchID : secondaryTouchID
        let rightTouchID = primaryIsLeft ? secondaryTouchID : primaryTouchID
        let leftPt = primaryIsLeft ? primaryPoint : secondaryPoint
        let rightPt = primaryIsLeft ? secondaryPoint : primaryPoint

        self.touchRoles[leftTouchID] = .left
        self.touchRoles[rightTouchID] = .right
        self.activeTouchIDs = [primaryTouchID, secondaryTouchID]
        self.left = ThumbTracker(index: anchorIndex, lastPoint: leftPt, lastTime: time)
        self.right = ThumbTracker(index: anchorIndex, lastPoint: rightPt, lastTime: time)
    }

    var selectedRange: Range<Int> {
        let lo = max(0, min(left.index, right.index))
        let hi = min(text.count, max(left.index, right.index))
        return lo..<hi
    }

    var presentation: TrackpadSelectionPresentation {
        let range = selectedRange
        let lo = range.lowerBound
        let hi = range.upperBound

        let beforeStart = max(0, lo - 18)
        let beforeSlice = String(text[beforeStart..<lo])
        let beforeText = beforeStart > 0 ? "…" + beforeSlice : beforeSlice

        let selectedText = String(text[lo..<hi])

        let afterEnd = min(text.count, hi + 18)
        let afterSlice = String(text[hi..<afterEnd])
        let afterText = afterEnd < text.count ? afterSlice + "…" : afterSlice

        return TrackpadSelectionPresentation(
            phase: phase,
            before: beforeText,
            selected: selectedText,
            after: afterText
        )
    }

    @discardableResult
    func move(touchID: Int, to point: CGPoint, time: TimeInterval) -> Bool {
        guard phase == .selecting, let role = touchRoles[touchID] else { return false }

        var tracker = (role == .left) ? left : right
        let oldIndex = tracker.index

        let dt = max(1.0 / 120.0, time - tracker.lastTime)
        let dx = point.x - tracker.lastPoint.x
        let dy = point.y - tracker.lastPoint.y
        tracker.lastPoint = point
        tracker.lastTime = time

        let speed = hypot(dx, dy) / dt
        let gain = TrackpadCursorController.gain(forSpeed: speed)
        tracker.residualX += dx * gain
        tracker.residualY += dy * gain

        var nextIndex = oldIndex
        let horizSteps = Int((tracker.residualX / Self.pointsPerCharacter).rounded(.towardZero))
        if horizSteps != 0 {
            tracker.residualX -= CGFloat(horizSteps) * Self.pointsPerCharacter
            nextIndex += horizSteps
        }

        if abs(tracker.residualY) >= Self.pointsPerLine {
            let lineSteps = Int((tracker.residualY / Self.pointsPerLine).rounded(.towardZero))
            if lineSteps != 0 {
                tracker.residualY -= CGFloat(lineSteps) * Self.pointsPerLine
                nextIndex = Self.moveVertically(from: nextIndex, lines: lineSteps, in: text)
            }
        }

        nextIndex = max(0, min(text.count, nextIndex))
        tracker.index = nextIndex

        if role == .left {
            left = tracker
        } else {
            right = tracker
        }
        return nextIndex != oldIndex
    }

    /// Records a thumb lifting. Returns `true` while the session remains alive (either waiting for
    /// the remaining thumb or showing the Copy/Cut/Delete/Cancel action strip).
    func lift(touchID: Int) -> Bool {
        activeTouchIDs.remove(touchID)
        if activeTouchIDs.isEmpty {
            if selectedRange.isEmpty {
                return false
            }
            phase = .actions
            return true
        }
        return true
    }

    @discardableResult
    func apply(
        _ action: TrackpadSelectionAction,
        to target: any KeyboardTextEditingTarget,
        pasteboardWriter: (String) -> Void = { UIPasteboard.general.string = $0 }
    ) -> Bool {
        let range = selectedRange
        let selected = String(text[range])

        switch action {
        case .cancel:
            return true

        case .copy:
            if !selected.isEmpty {
                pasteboardWriter(selected)
            }
            return true

        case .cut, .delete:
            guard !range.isEmpty else { return true }
            let curBefore = target.documentContextBeforeInput ?? ""
            let curAfter = target.documentContextAfterInput ?? ""
            let tailCount = min(32, beforeCursorAnchor.count)
            let headCount = min(32, afterCursorAnchor.count)
            guard curBefore.suffix(tailCount) == beforeCursorAnchor.suffix(tailCount),
                  curAfter.prefix(headCount) == afterCursorAnchor.prefix(headCount) else {
                return false
            }

            if action == .cut {
                pasteboardWriter(selected)
            }

            let offset = utf16Offsets[range.upperBound] - utf16Offsets[anchorIndex]
            if offset != 0 {
                target.adjustTextPosition(byCharacterOffset: offset)
            }
            let deleteCount = range.upperBound - range.lowerBound
            for _ in 0..<deleteCount {
                target.deleteBackward()
            }
            return true
        }
    }

    private static func moveVertically(from idx: Int, lines: Int, in chars: [Character]) -> Int {
        guard lines != 0, !chars.isEmpty else { return idx }
        var cur = max(0, min(chars.count, idx))
        var col = 0
        var scan = cur
        while scan > 0 && chars[scan - 1] != "\n" {
            scan -= 1
            col += 1
        }

        var remaining = lines
        if remaining < 0 {
            var lineStart = scan
            while remaining < 0 && lineStart > 0 {
                var prevEnd = lineStart - 1
                var prevStart = prevEnd
                while prevStart > 0 && chars[prevStart - 1] != "\n" {
                    prevStart -= 1
                }
                lineStart = prevStart
                cur = min(prevEnd, prevStart + col)
                remaining += 1
            }
            if remaining < 0 { cur = 0 }
        } else {
            var lineStart = scan
            while remaining > 0 {
                var lineEnd = lineStart
                while lineEnd < chars.count && chars[lineEnd] != "\n" {
                    lineEnd += 1
                }
                guard lineEnd < chars.count else {
                    cur = chars.count
                    break
                }
                let nextStart = lineEnd + 1
                var nextEnd = nextStart
                while nextEnd < chars.count && chars[nextEnd] != "\n" {
                    nextEnd += 1
                }
                cur = min(nextEnd, nextStart + col)
                lineStart = nextStart
                remaining -= 1
            }
        }
        return max(0, min(chars.count, cur))
    }
}
