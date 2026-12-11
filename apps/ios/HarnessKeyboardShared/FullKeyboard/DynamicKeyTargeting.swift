import CoreGraphics
import Foundation

/// Combines learned per-key personal touch centers with next-letter statistical target expansion
/// so likely bordering keys claim a few edge points without moving keycap visuals.
nonisolated enum DynamicKeyTargeting {
    static let letterReach: CGFloat = 5.5
    static let letterOddsPerPoint: Double = 0.78
    static let personalHitShrink: CGFloat = 0.75
    static let personalHitReach: CGFloat = 0.20
    static let personalHitMargin: Double = 0.50
    static let sigmaX: Double = 0.42
    static let sigmaY: Double = 0.46

    struct Resolution: Equatable, Sendable {
        let key: KeyboardKeyItem
        let stockKey: KeyboardKeyItem
        let claimedByNextLetter: Bool
        let claimedByPersonal: Bool

        var wasClaimed: Bool {
            claimedByNextLetter || claimedByPersonal
        }
    }

    static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }

    static func personalKey(
        at point: CGPoint,
        stock: KeyboardKeyItem,
        layout: KeyboardPlaneLayout,
        offsets: [Character: CGVector]
    ) -> KeyboardKeyItem? {
        guard !offsets.isEmpty,
              !layout.letterCenters.isEmpty,
              asciiLetter(of: stock) != nil,
              layout.keyPitch.width > 0,
              layout.keyPitch.height > 0 else {
            return nil
        }

        let sx = layout.keyPitch.width * CGFloat(sigmaX)
        let sy = layout.keyPitch.height * CGFloat(sigmaY)

        func cost(_ item: KeyboardKeyItem, shifted: Bool) -> Double {
            let offset: CGVector
            if shifted, let ch = asciiLetter(of: item) {
                offset = offsets[ch] ?? .zero
            } else {
                offset = .zero
            }
            let dx = (point.x - (item.frame.midX + personalHitShrink * offset.dx)) / sx
            let dy = (point.y - (item.frame.midY + personalHitShrink * offset.dy)) / sy
            return 0.5 * Double(dx * dx + dy * dy)
        }

        let personalStock = cost(stock, shifted: true)
        let stockStock = cost(stock, shifted: false)
        var best = stock
        var bestCost = personalStock - personalHitMargin

        for other in layout.keys where other.kind != stock.kind && asciiLetter(of: other) != nil {
            let dx = max(other.hitFrame.minX - point.x, 0, point.x - other.hitFrame.maxX)
            let dy = max(other.hitFrame.minY - point.y, 0, point.y - other.hitFrame.maxY)
            guard dx <= personalHitReach * layout.keyPitch.width,
                  dy <= personalHitReach * layout.keyPitch.height else {
                continue
            }
            let fit = cost(other, shifted: true)
            let stockAdvantage = max(0, stockStock - cost(other, shifted: false))
            guard personalStock - fit > stockAdvantage + personalHitMargin else { continue }
            if fit < bestCost {
                best = other
                bestCost = fit
            }
        }

        return best.kind == stock.kind ? nil : best
    }

    static func resolveKey(
        at point: CGPoint,
        layout: KeyboardPlaneLayout,
        beforeInput: String?,
        dynamicEnabled: Bool,
        isCapsLock: Bool,
        personalOffsets: [Character: CGVector],
        lexicon: SwipeLexicon = .shared
    ) -> Resolution? {
        guard let stock = layout.key(at: point) else { return nil }

        let personal = personalKey(at: point, stock: stock, layout: layout, offsets: personalOffsets)
        let current = personal ?? stock
        let claimedPersonal = personal != nil && personal != stock

        guard dynamicEnabled,
              !isCapsLock,
              !layout.letterCenters.isEmpty,
              let ownChar = asciiLetter(of: current),
              let prefix = prefixForNextLetter(in: beforeInput ?? "") else {
            return Resolution(
                key: current,
                stockKey: stock,
                claimedByNextLetter: false,
                claimedByPersonal: claimedPersonal
            )
        }

        let near = layout.keys.filter {
            $0.kind != current.kind
                && asciiLetter(of: $0) != nil
                && distance(from: point, to: $0.hitFrame) < letterReach
        }
        guard !near.isEmpty, let mass = lexicon.nextLetterMass(after: prefix) else {
            return Resolution(
                key: current,
                stockKey: stock,
                claimedByNextLetter: false,
                claimedByPersonal: claimedPersonal
            )
        }

        let total = mass.reduce(0, +)
        func odds(_ ch: Character) -> Double? {
            guard let ascii = ch.asciiValue, ascii >= 97, ascii <= 122 else { return nil }
            return log(mass[Int(ascii) - 97] + total * 1e-4)
        }

        guard let ownOdds = odds(ownChar) else {
            return Resolution(
                key: current,
                stockKey: stock,
                claimedByNextLetter: false,
                claimedByPersonal: claimedPersonal
            )
        }

        var best = current
        var bestScore = ownOdds
        for other in near {
            guard let otherChar = asciiLetter(of: other),
                  let otherOdds = odds(otherChar) else { continue }
            let dist = Double(distance(from: point, to: other.hitFrame))
            let score = otherOdds - letterOddsPerPoint * dist
            if score > bestScore {
                best = other
                bestScore = score
            }
        }

        return Resolution(
            key: best,
            stockKey: stock,
            claimedByNextLetter: best.kind != current.kind,
            claimedByPersonal: claimedPersonal
        )
    }

    static func spatialTapCost(
        tap: CGPoint,
        letter: Character,
        layout: KeyboardPlaneLayout,
        personalOffsets: [Character: CGVector] = [:]
    ) -> Double? {
        guard let lower = asciiCharacter(letter),
              let center = layout.letterCenters[lower],
              layout.keyPitch.width > 0,
              layout.keyPitch.height > 0 else {
            return nil
        }
        let offset = personalOffsets[lower] ?? .zero
        let sx = layout.keyPitch.width * CGFloat(sigmaX)
        let sy = layout.keyPitch.height * CGFloat(sigmaY)
        let dx = (tap.x - (center.x + offset.dx)) / sx
        let dy = (tap.y - (center.y + offset.dy)) / sy
        return min(9.0, 0.5 * Double(dx * dx + dy * dy))
    }

    static func prefixForNextLetter(in before: String) -> String? {
        if before.isEmpty { return "" }

        var chars: [Character] = []
        var idx = before.endIndex
        while idx > before.startIndex {
            idx = before.index(before: idx)
            let ch = before[idx]
            if ch.isLetter {
                chars.append(ch)
            } else {
                // Only start a dynamic word context after whitespace or opening punctuation.
                if ch.isWhitespace || "([{\"'“‘".contains(ch) {
                    break
                }
                return nil
            }
        }

        if chars.isEmpty {
            guard let last = before.last,
                  last.isWhitespace || "([{\"'“‘".contains(last) else {
                return nil
            }
            return ""
        }

        let token = String(chars.reversed()).lowercased()
        guard token.allSatisfy({ $0 >= "a" && $0 <= "z" }) else { return nil }
        return token
    }

    static func asciiLetter(of item: KeyboardKeyItem) -> Character? {
        guard !item.isNumberRow, let raw = item.character, raw.count == 1, let first = raw.first else { return nil }
        return asciiCharacter(first)
    }

    private static func asciiCharacter(_ ch: Character) -> Character? {
        let lower = String(ch).lowercased()
        guard lower.count == 1,
              let first = lower.first,
              let ascii = first.asciiValue,
              ascii >= 97, ascii <= 122 else {
            return nil
        }
        return first
    }
}
