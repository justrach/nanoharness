import CoreGraphics
import Foundation
import QuartzCore

/// Geometry snapshot for one 3-row letter key plane used by adaptive touch learning.
nonisolated struct AdaptiveTouchGeometry: Equatable, Sendable {
    struct AdjacentPair: Equatable, Sendable {
        var left: Int
        var right: Int
    }

    struct StackedPair: Equatable, Sendable {
        var upper: Int
        var lower: Int
    }

    var key: UInt64
    var letters: [Character]
    var frames: [CGRect]
    var hitFrames: [CGRect]
    var isRightZone: [Bool]
    var adjacentPairs: [AdjacentPair]
    var stackedPairs: [StackedPair]
    var rows: [Int]
    var columns: [Int]
    var duplicated: [Bool]
    var pitch: CGSize

    init?(layout: KeyboardPlaneLayout) {
        guard !layout.letterCenters.isEmpty,
              layout.keyPitch.width > 0,
              layout.keyPitch.height > 0 else {
            return nil
        }

        let pitchWidth = layout.keyPitch.width
        let pitchHeight = layout.keyPitch.height
        let midline = layout.keysFrame.midX

        var letters: [Character] = []
        var frames: [CGRect] = []
        var hitFrames: [CGRect] = []
        var rowsSeen: [Int] = []
        var isRightZone: [Bool] = []
        var signature = "\(Int((layout.size.width / 10).rounded()))|\(Int((pitchHeight * 4).rounded()))|"

        for item in layout.keys where !item.isNumberRow {
            guard let ch = DynamicKeyTargeting.asciiLetter(of: item),
                  letters.count < AdaptiveTouchModel.slotLimit else {
                continue
            }
            let right = item.frame.midX > midline + 1
            letters.append(ch)
            frames.append(item.frame)
            hitFrames.append(item.hitFrame)
            rowsSeen.append(item.row)
            isRightZone.append(right)
            signature.append(ch)
            signature.append("\(item.row)\(right ? "r" : "")")
        }

        guard letters.count >= 20, Set(rowsSeen).count >= 3 else {
            return nil
        }

        var duplicated = [Bool](repeating: false, count: letters.count)
        for i in letters.indices where letters.filter({ $0 == letters[i] }).count > 1 {
            duplicated[i] = true
        }

        var pairs: [AdjacentPair] = []
        var columns = [Int](repeating: 0, count: letters.count)
        let byRow = Dictionary(grouping: letters.indices, by: { rowsSeen[$0] })
        for rowIndices in byRow.values {
            let sorted = rowIndices.sorted { frames[$0].midX < frames[$1].midX }
            for (column, slot) in sorted.enumerated() {
                columns[slot] = column
            }
            guard sorted.count >= 2 else { continue }
            for k in 0..<(sorted.count - 1) {
                let l = sorted[k]
                let r = sorted[k + 1]
                let dx = frames[r].midX - frames[l].midX
                if dx > 0, dx <= 1.5 * pitchWidth {
                    pairs.append(AdjacentPair(left: l, right: r))
                }
            }
        }
        pairs.sort { $0.left == $1.left ? $0.right < $1.right : $0.left < $1.left }

        let rowOrder = Set(rowsSeen).sorted()
        let rows = rowsSeen.map { rowOrder.firstIndex(of: $0) ?? 0 }
        var stacked: [StackedPair] = []
        for upper in letters.indices {
            for lower in letters.indices
            where rows[lower] == rows[upper] + 1
                && abs(frames[lower].midX - frames[upper].midX) <= 0.75 * pitchWidth {
                stacked.append(StackedPair(upper: upper, lower: lower))
            }
        }

        self.letters = letters
        self.frames = frames
        self.hitFrames = hitFrames
        self.isRightZone = isRightZone
        self.adjacentPairs = pairs
        self.stackedPairs = stacked
        self.rows = rows
        self.columns = columns
        self.duplicated = duplicated
        self.key = Self.fnv1a64(signature)
        self.pitch = CGSize(width: pitchWidth, height: pitchHeight)
    }

    static func fnv1a64(_ text: String) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            h ^= UInt64(byte)
            h = h &* 0x100_0000_01B3
        }
        return h == 0 ? 1 : h
    }

    func slot(at point: CGPoint) -> Int? {
        hitFrames.firstIndex { $0.contains(point) }
    }

    func slot(for letter: Character, near point: CGPoint) -> Int? {
        guard let lower = letter.lowercased().first else { return nil }
        var best: Int?
        var bestDistance = CGFloat.infinity
        for i in letters.indices where letters[i] == lower {
            let d = hypot(frames[i].midX - point.x, frames[i].midY - point.y)
            if d < bestDistance {
                best = i
                bestDistance = d
            }
        }
        return best
    }
}

/// Exponentially weighted sufficient statistics for one thumb zone (left/right half), in key pitches.
nonisolated struct AdaptiveTouchZoneStats: Codable, Equatable, Sendable {
    var weight: Float = 0
    var meanX: Float = 0
    var meanY: Float = 0

    mutating func add(x: Float, y: Float, weight w: Float) {
        guard w > 0 else { return }
        weight = min(AdaptiveTouchModel.maxWeight, weight + w)
        let eta = min(1, max(w / weight, AdaptiveTouchModel.zoneAlpha * w))
        meanX += eta * (x - meanX)
        meanY += eta * (y - meanY)
    }
}

/// Exponentially weighted sufficient statistics and promoted snapshot offset for one letter slot.
nonisolated struct AdaptiveTouchSlotStats: Codable, Equatable, Sendable {
    var weight: Float = 0
    var meanX: Float = 0
    var meanY: Float = 0
    var variance: Float = 0
    var snapX: Float = 0
    var snapY: Float = 0

    mutating func add(x: Float, y: Float, weight w: Float) {
        guard w > 0 else { return }
        weight = min(AdaptiveTouchModel.maxWeight, weight + w)
        let eta = min(1, max(w / weight, AdaptiveTouchModel.slotAlpha * w))
        let dx = x - meanX
        let dy = y - meanY
        meanX += eta * dx
        meanY += eta * dy
        variance = max(0, (1 - eta) * (variance + eta * (dx * dx + dy * dy)))
    }
}

/// Hierarchical Empirical Bayes + recency EMA per-key touch-offset model.
///
/// Stores only pitch-normalized floating-point statistics per key slot and thumb zone —
/// never keystroke sequences, characters, or typed text.
nonisolated struct AdaptiveTouchModel: Codable, Equatable, Sendable {
    static let contextLimit = 4
    static let slotLimit = 32
    static let candidateTaps = 25
    static let promotionEvery = 25
    static let activeTaps = 120
    static let activeSessions = 2
    static let boundX: Float = 0.32
    static let boundY: Float = 0.40
    static let minNeighborDeltaX: Float = -0.25
    static let minStackedDeltaY: Float = -0.30
    static let step: Float = 0.04
    static let snapScale: Float = 256
    static let maxWeight: Float = 375
    static let zoneAlpha: Float = 0.00813
    static let slotAlpha: Float = 0.02
    static let globalPrior: Float = 25
    static let zonePrior: Float = 15
    static let keyPrior: Float = 40
    static let minEffectiveZoneShift: Float = 0.08
    static let maxUnimodalVariance: Float = 0.20

    struct Context: Codable, Equatable, Sendable {
        var geometry: UInt64 = 0
        var regime: UInt8 = 0
        var hasSnapshot = false
        var inUse = false
        var learning = false
        var bimodal = false
        var sessions: UInt16 = 0
        var lastUsed: UInt32 = 0
        var accepted: UInt32 = 0
        var sessionStamp: UInt32 = 0
        var sincePromotion: UInt32 = 0
        var promotions: UInt32 = 0
        var weak: UInt32 = 0
        var picked: UInt32 = 0
        var strong: UInt32 = 0
        var zoneLeft = AdaptiveTouchZoneStats()
        var zoneRight = AdaptiveTouchZoneStats()

        var isActiveEligible: Bool {
            hasSnapshot && !bimodal
                && accepted >= UInt32(AdaptiveTouchModel.activeTaps)
                && sessions >= UInt16(AdaptiveTouchModel.activeSessions)
        }
    }

    var generation: TimeInterval = 0
    var clock: UInt32 = 0
    var session: UInt32 = 0
    var contexts = [Context](repeating: Context(), count: contextLimit)
    var slots = [AdaptiveTouchSlotStats](repeating: AdaptiveTouchSlotStats(), count: contextLimit * slotLimit)

    init() {}

    @inline(__always) static func slotIndex(_ context: Int, _ slot: Int) -> Int {
        context * slotLimit + slot
    }

    func offset(context: Int, slot: Int) -> (x: Float, y: Float) {
        let s = slots[Self.slotIndex(context, slot)]
        return (s.snapX, s.snapY)
    }

    func context(geometry: UInt64, regime: UInt8) -> Int? {
        contexts.firstIndex { $0.geometry == geometry && $0.regime == regime }
    }

    mutating func ensureContext(geometry: UInt64, regime: UInt8) -> Int {
        clock &+= 1
        if let found = context(geometry: geometry, regime: regime) {
            contexts[found].lastUsed = clock
            return found
        }
        let free = contexts.firstIndex { $0.geometry == 0 }
            ?? contexts.indices.min { contexts[$0].lastUsed < contexts[$1].lastUsed }!
        clear(free)
        contexts[free].geometry = geometry
        contexts[free].regime = regime
        contexts[free].lastUsed = clock
        return free
    }

    mutating func clear(_ c: Int) {
        contexts[c] = Context()
        let base = Self.slotIndex(c, 0)
        for i in base..<(base + Self.slotLimit) {
            slots[i] = AdaptiveTouchSlotStats()
        }
    }

    mutating func add(context c: Int, slot: Int, isRight: Bool, x: Float, y: Float, weight w: Float) {
        guard w > 0, slot >= 0, slot < Self.slotLimit else { return }
        if isRight {
            contexts[c].zoneRight.add(x: x, y: y, weight: w)
        } else {
            contexts[c].zoneLeft.add(x: x, y: y, weight: w)
        }
        slots[Self.slotIndex(c, slot)].add(x: x, y: y, weight: w)
        contexts[c].accepted = min(UInt32(UInt16.max), contexts[c].accepted &+ 1)
        contexts[c].sincePromotion &+= 1
    }

    /// Computes 3-stage Empirical Bayes posterior offsets (`Global -> HandZone -> Key`),
    /// checks unimodal spread, steps at most `step` pitch per promotion, clamps inside
    /// `[-boundX, boundX] x [-boundY, boundY]`, and preserves minimum neighbor separation.
    mutating func promote(context c: Int, geometry: AdaptiveTouchGeometry) {
        let count = min(geometry.letters.count, Self.slotLimit)
        let base = Self.slotIndex(c, 0)

        var varWeightedSum: Float = 0
        var varWeightTotal: Float = 0
        for s in 0..<count {
            let st = slots[base + s]
            if st.weight >= 4 {
                varWeightedSum += st.weight * st.variance
                varWeightTotal += st.weight
            }
        }
        if varWeightTotal >= 16, (varWeightedSum / varWeightTotal) > Self.maxUnimodalVariance {
            contexts[c].bimodal = true
            contexts[c].inUse = false
            contexts[c].sincePromotion = 0
            return
        }
        contexts[c].bimodal = false

        let zl = contexts[c].zoneLeft
        let zr = contexts[c].zoneRight
        let totalW = zl.weight + zr.weight
        let sumGlobalX = zl.weight * zl.meanX + zr.weight * zr.meanX
        let sumGlobalY = zl.weight * zl.meanY + zr.weight * zr.meanY
        let globalX = sumGlobalX / (totalW + Self.globalPrior)
        let globalY = sumGlobalY / (totalW + Self.globalPrior)

        let leftX = (zl.weight * zl.meanX + Self.zonePrior * globalX) / (zl.weight + Self.zonePrior)
        let leftY = (zl.weight * zl.meanY + Self.zonePrior * globalY) / (zl.weight + Self.zonePrior)
        let rightX = (zr.weight * zr.meanX + Self.zonePrior * globalX) / (zr.weight + Self.zonePrior)
        let rightY = (zr.weight * zr.meanY + Self.zonePrior * globalY) / (zr.weight + Self.zonePrior)

        var muX = [Float](repeating: 0, count: count)
        var muY = [Float](repeating: 0, count: count)
        var spreadSum: Float = 0
        var spreadWeight: Float = 0
        for s in 0..<count {
            let isRight = geometry.isRightZone[s]
            let hx = isRight ? rightX : leftX
            let hy = isRight ? rightY : leftY
            let st = slots[base + s]
            muX[s] = (st.weight * st.meanX + Self.keyPrior * hx) / (st.weight + Self.keyPrior)
            muY[s] = (st.weight * st.meanY + Self.keyPrior * hy) / (st.weight + Self.keyPrior)
            spreadSum += st.weight * (muX[s] * muX[s] + muY[s] * muY[s])
            spreadWeight += st.weight
        }
        let keysMag = spreadWeight > 0 ? (spreadSum / spreadWeight).squareRoot() : 0

        let leftMag = (leftX * leftX + leftY * leftY).squareRoot()
        let rightMag = (rightX * rightX + rightY * rightY).squareRoot()
        if max(leftMag, rightMag, keysMag) < Self.minEffectiveZoneShift {
            for s in 0..<count {
                slots[base + s].snapX = 0
                slots[base + s].snapY = 0
            }
            contexts[c].hasSnapshot = false
            contexts[c].inUse = false
            contexts[c].sincePromotion = 0
            return
        }

        var nextX = [Int](repeating: 0, count: count)
        var nextY = [Int](repeating: 0, count: count)
        for s in 0..<count {
            let st = slots[base + s]
            nextX[s] = Self.quantized(Self.clamp(muX[s], st.snapX - Self.step, st.snapX + Self.step), bound: Self.boundX)
            nextY[s] = Self.quantized(Self.clamp(muY[s], st.snapY - Self.step, st.snapY + Self.step), bound: Self.boundY)
        }
        Self.separate(x: &nextX, y: &nextY, geometry: geometry)
        for s in 0..<count {
            slots[base + s].snapX = Float(nextX[s]) / Self.snapScale
            slots[base + s].snapY = Float(nextY[s]) / Self.snapScale
        }
        contexts[c].hasSnapshot = true
        contexts[c].sincePromotion = 0
        contexts[c].promotions &+= 1
    }

    @inline(__always) private static func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
        min(hi, max(lo, v))
    }

    static func quantized(_ offset: Float, bound: Float) -> Int {
        Int((clamp(offset, -bound, bound) * snapScale).rounded(.towardZero))
    }

    static func separate(x: inout [Int], y: inout [Int], geometry: AdaptiveTouchGeometry) {
        let count = min(x.count, y.count, geometry.letters.count)
        keepApart(
            &x,
            count: count,
            rank: geometry.columns,
            slack: Int((-minNeighborDeltaX * snapScale).rounded(.down)),
            pairs: geometry.adjacentPairs.map { ($0.left, $0.right) }
        )
        keepApart(
            &y,
            count: count,
            rank: geometry.rows,
            slack: Int((-minStackedDeltaY * snapScale).rounded(.down)),
            pairs: geometry.stackedPairs.map { ($0.upper, $0.lower) }
        )
    }

    private static func keepApart(_ values: inout [Int], count: Int, rank: [Int], slack: Int, pairs: [(Int, Int)]) {
        guard count > 0, rank.count >= count, slack >= 0 else { return }
        var before = [[Int]](repeating: [], count: count)
        var after = [[Int]](repeating: [], count: count)
        for (a, b) in pairs where a < count && b < count && rank[b] == rank[a] + 1 {
            before[b].append(a)
            after[a].append(b)
        }
        let z = (0..<count).map { values[$0] + rank[$0] * slack }
        let order = (0..<count).sorted { rank[$0] == rank[$1] ? $0 < $1 : rank[$0] < rank[$1] }
        var highest = z
        var lowest = z
        for i in order {
            for a in before[i] { highest[i] = max(highest[i], highest[a]) }
        }
        for i in order.reversed() {
            for b in after[i] { lowest[i] = min(lowest[i], lowest[b]) }
        }
        for i in 0..<count {
            let sum = highest[i] + lowest[i]
            let mid = sum >= 0 ? sum / 2 : (sum - 1) / 2
            values[i] = mid - rank[i] * slack
        }
    }
}

/// One key tap staged for adaptive touch validation.
nonisolated struct AdaptiveTouchTap: Equatable, Sendable {
    var x: Float
    var y: Float
    var letter: Character
    var usable: Bool
    var erasedX: Float = 0
    var erasedY: Float = 0
    var erasedLetter: Character?

    var point: CGPoint { CGPoint(x: CGFloat(x), y: CGFloat(y)) }
    var erasedPoint: CGPoint { CGPoint(x: CGFloat(erasedX), y: CGFloat(erasedY)) }
}

/// One-word staging buffer ensuring autocorrected, reverted, or claimed taps never contaminate learning.
nonisolated struct AdaptiveTouchSpans: Sendable {
    enum Outcome: Equatable, Sendable {
        case typed
        case kept
        case picked
        case corrected
    }

    struct Span: Equatable, Sendable {
        var taps: [AdaptiveTouchTap]
        var labels: [Character]
        var outcome: Outcome
        var geometry: UInt64
        var at: TimeInterval
        var retyped: Bool
    }

    static let wordLimit = 32
    static let erasedLimit = 8
    static let pendingLimit = 2
    static let timeout: TimeInterval = 30
    static let changedLetterLimit = 2

    private(set) var word: [AdaptiveTouchTap] = []
    private(set) var pending: [Span] = []
    private var erased: [(position: Int, tap: AdaptiveTouchTap)] = []
    private var wordGeometry: UInt64 = 0
    private var wordKept = false
    private var wordBroken = false
    private var eraseBase: Int?
    private var lastAt: TimeInterval = 0

    var isEmpty: Bool { word.isEmpty && pending.isEmpty }

    mutating func forget() {
        word.removeAll(keepingCapacity: true)
        erased.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        resetWordState()
    }

    private mutating func resetWordState() {
        wordKept = false
        wordBroken = false
        eraseBase = nil
    }

    mutating func typed(_ tap: AdaptiveTouchTap, geometry: UInt64, now: TimeInterval) {
        if !word.isEmpty, geometry != wordGeometry || now - lastAt > Self.timeout {
            word.removeAll(keepingCapacity: true)
            erased.removeAll(keepingCapacity: true)
            resetWordState()
        }
        if word.isEmpty { wordGeometry = geometry }
        lastAt = now
        guard word.count < Self.wordLimit else {
            wordBroken = true
            return
        }
        var nextTap = tap
        if let i = erased.lastIndex(where: { $0.position == word.count }) {
            let gone = erased[i].tap
            nextTap.erasedX = gone.x
            nextTap.erasedY = gone.y
            nextTap.erasedLetter = gone.letter
            erased.remove(at: i)
        }
        word.append(nextTap)
    }

    mutating func willDelete(before: String?) {
        guard let last = before?.last else { return forget() }
        if last.isLetter {
            guard !word.isEmpty else { return forget() }
            if eraseBase == nil { eraseBase = word.count }
            var tap = word.removeLast()
            wordKept = false
            if let letter = tap.erasedLetter {
                tap = AdaptiveTouchTap(x: tap.erasedX, y: tap.erasedY, letter: letter, usable: true)
            }
            guard tap.usable else { return }
            if erased.count == Self.erasedLimit { erased.remove(at: 0) }
            erased.append((word.count, tap))
        } else if last == " ", word.isEmpty, let span = pending.last,
                  span.outcome == .typed || span.outcome == .kept,
                  Self.endsWithWord(Substring(before!.dropLast()), span.labels) {
            pending.removeLast()
            word = span.taps
            wordGeometry = span.geometry
            erased.removeAll(keepingCapacity: true)
            resetWordState()
            wordKept = span.outcome == .kept
        } else {
            forget()
        }
    }

    mutating func undone() {
        forget()
    }

    mutating func finish(
        token: String?,
        corrected: String? = nil,
        picked: String? = nil,
        overCorrection: Bool = false,
        before: String?,
        now: TimeInterval
    ) -> [Span] {
        guard !word.isEmpty else { return [] }
        let previous = Self.withoutLastWord(before ?? "")
        var stood: [Span] = []
        for span in pending where now - span.at <= Self.timeout && Self.endsWithWord(previous, span.labels) {
            stood.append(span)
        }
        pending.removeAll(keepingCapacity: true)

        if let nextSpan = buildSpan(token: token, corrected: corrected, picked: picked, overCorrection: overCorrection, now: now) {
            pending.append(nextSpan)
        }
        if pending.count > Self.pendingLimit {
            pending.removeFirst(pending.count - Self.pendingLimit)
        }

        word.removeAll(keepingCapacity: true)
        erased.removeAll(keepingCapacity: true)
        resetWordState()
        return stood
    }

    private func buildSpan(
        token: String?,
        corrected: String?,
        picked: String?,
        overCorrection: Bool,
        now: TimeInterval
    ) -> Span? {
        guard !wordBroken else { return nil }
        if corrected != nil {
            return Span(taps: [], labels: [], outcome: .corrected, geometry: wordGeometry, at: now, retyped: false)
        }
        let targetWord = picked ?? token
        guard let targetWord else { return nil }
        let labels = targetWord.lowercased().compactMap { ch -> Character? in
            let s = String(ch)
            guard let ascii = s.first?.asciiValue, ascii >= 97, ascii <= 122 else { return nil }
            return s.first
        }
        guard labels.count == targetWord.count, labels.count == word.count else { return nil }

        let changed = zip(word, labels).reduce(0) { count, pair in
            guard let gone = pair.0.erasedLetter else { return count }
            return gone != pair.1 ? count + 1 : count
        }
        let retyped = eraseBase == word.count && erased.isEmpty && changed > 0 && changed <= Self.changedLetterLimit

        if let picked {
            guard !overCorrection, labels.count == picked.count else { return nil }
            return Span(taps: word, labels: labels, outcome: .picked, geometry: wordGeometry, at: now, retyped: retyped)
        }
        return Span(
            taps: word,
            labels: labels,
            outcome: wordKept ? .kept : .typed,
            geometry: wordGeometry,
            at: now,
            retyped: retyped
        )
    }

    private static func withoutLastWord(_ before: String) -> Substring {
        var idx = before.endIndex
        while idx > before.startIndex {
            let prev = before.index(before: idx)
            if !before[prev].isWhitespace { break }
            idx = prev
        }
        while idx > before.startIndex {
            let prev = before.index(before: idx)
            if !before[prev].isLetter { break }
            idx = prev
        }
        return before[..<idx]
    }

    private static func endsWithWord(_ text: Substring, _ labels: [Character]) -> Bool {
        var idx = text.endIndex
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            if text[prev].isLetter { break }
            idx = prev
        }
        var li = labels.count
        while li > 0 {
            guard idx > text.startIndex else { return false }
            idx = text.index(before: idx)
            li -= 1
            guard let c = text[idx].lowercased().first, c == labels[li] else { return false }
        }
        if idx > text.startIndex {
            let beforeStart = text[text.index(before: idx)]
            if beforeStart.isLetter { return false }
        }
        return true
    }
}

/// On-device controller learning personal per-key touch offsets with automatic regime
/// detection and online log-likelihood fallback.
@MainActor
final class AdaptiveTouchController {
    enum Storage: Equatable {
        case file(URL)
        case memory
    }

    static let monitorWindow = 32
    static let monitorMinimum = 16
    static let disengageAxis: Float = -0.06
    static let disengageGain: Float = -0.10
    static let switchAxis: Float = -0.08
    static let switchGain: Float = -0.12
    static let engageAxis: Float = -0.02
    static let minEngageGain: Float = 0.035
    static let weakQuality: Float = 1
    static let pickedQuality: Float = 2
    static let strongQuality: Float = 3
    static let maxAdmitPitches: CGFloat = 0.85
    static let huberFlatPitches: CGFloat = 0.55
    static let saveEveryWords = 15
    static let saveEveryTaps = 75

    let storage: Storage
    private let resetAtProvider: () -> TimeInterval
    private let summaryReporter: (Int, Bool) -> Void
    private let insightsReporter: ([KeyboardOffCenterInsight]) -> Void
    private(set) var model: AdaptiveTouchModel
    var onChange: (() -> Void)?
    var clock: () -> TimeInterval = { CACurrentMediaTime() }
    var wordValidator: ((String) -> Bool)?

    private(set) var geometry: AdaptiveTouchGeometry?
    private(set) var version = 0
    private var spans = AdaptiveTouchSpans()
    private var gains = [Float](repeating: 0, count: AdaptiveTouchModel.contextLimit * AdaptiveTouchController.monitorWindow * 2)
    private var gainCount = [Int](repeating: 0, count: AdaptiveTouchModel.contextLimit)
    private var gainHead = [Int](repeating: 0, count: AdaptiveTouchModel.contextLimit)
    private var unsaved = 0
    private var unsavedWords = 0
    private var offsetsCache: (geometry: UInt64, version: Int, offsets: [Character: CGVector])?

    private static let writerQueue = DispatchQueue(label: "dev.codegraff.keyboard.adaptive-touch.writer", qos: .utility)

    init(
        storage: Storage = .file(KeyboardAppGroup.adaptiveTouchFileURL),
        resetAtProvider: @escaping () -> TimeInterval = { KeyboardBridge.shared.adaptiveTouchResetAt },
        summaryReporter: @escaping (Int, Bool) -> Void = { taps, active in
            KeyboardBridge.shared.adaptiveTouchSummary = (taps, active)
        },
        insightsReporter: @escaping ([KeyboardOffCenterInsight]) -> Void = { insights in
            KeyboardBridge.shared.adaptiveTouchOffCenterInsights = insights
        }
    ) {
        self.storage = storage
        self.resetAtProvider = resetAtProvider
        self.summaryReporter = summaryReporter
        self.insightsReporter = insightsReporter

        var loadedModel = AdaptiveTouchModel()
        let resetAt = resetAtProvider()
        if case .file(let url) = storage,
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(AdaptiveTouchModel.self, from: data),
           decoded.generation >= resetAt {
            loadedModel = decoded
        } else if case .file(let url) = storage {
            try? FileManager.default.removeItem(at: url)
        }
        loadedModel.generation = max(loadedModel.generation, resetAt)
        self.model = loadedModel
    }

    var isActive: Bool {
        guard let geometry else { return false }
        return model.contexts.contains { $0.geometry == geometry.key && $0.inUse && !$0.bimodal }
    }

    var anyActive: Bool {
        model.contexts.contains { $0.inUse && !$0.bimodal }
    }

    var totalAcceptedTaps: Int {
        Int(model.contexts.map(\.accepted).max() ?? 0)
    }

    func sync(layout: KeyboardPlaneLayout) {
        let next = AdaptiveTouchGeometry(layout: layout)
        guard next != geometry else { return }
        if next?.key != geometry?.key || next?.frames != geometry?.frames {
            spans.forget()
        }
        geometry = next
    }

    func offsets(for layout: KeyboardPlaneLayout) -> [Character: CGVector] {
        sync(layout: layout)
        guard let geometry else { return [:] }
        if let cache = offsetsCache, cache.geometry == geometry.key, cache.version == version {
            return cache.offsets
        }
        var out: [Character: CGVector] = [:]
        if let c = model.contexts.firstIndex(where: {
            $0.geometry == geometry.key && $0.inUse && $0.hasSnapshot && !$0.bimodal
        }) {
            var x = geometry.letters.indices.map {
                AdaptiveTouchModel.quantized(model.offset(context: c, slot: $0).x, bound: AdaptiveTouchModel.boundX)
            }
            var y = geometry.letters.indices.map {
                AdaptiveTouchModel.quantized(model.offset(context: c, slot: $0).y, bound: AdaptiveTouchModel.boundY)
            }
            AdaptiveTouchModel.separate(x: &x, y: &y, geometry: geometry)
            for s in geometry.letters.indices where !geometry.duplicated[s] {
                guard x[s] != 0 || y[s] != 0 else { continue }
                out[geometry.letters[s]] = CGVector(
                    dx: CGFloat(Float(x[s]) / AdaptiveTouchModel.snapScale) * geometry.pitch.width,
                    dy: CGFloat(Float(y[s]) / AdaptiveTouchModel.snapScale) * geometry.pitch.height
                )
            }
        }
        offsetsCache = (geometry.key, version, out)
        return out
    }

    func beginSession() {
        spans.forget()
        model.session &+= 1
        applyResetIfNeeded()
    }

    func forget() {
        spans.forget()
    }

    func applyResetIfNeeded() {
        let resetAt = resetAtProvider()
        guard resetAt > model.generation else { return }
        let hadProfile = model.contexts.contains(where: \.inUse)
        model = AdaptiveTouchModel()
        model.generation = resetAt
        spans.forget()
        for i in gainCount.indices {
            gainCount[i] = 0
            gainHead[i] = 0
        }
        unsaved = 0
        unsavedWords = 0
        if case .file(let url) = storage {
            try? FileManager.default.removeItem(at: url)
        }
        summaryReporter(0, false)
        insightsReporter([])
        if hadProfile { changed() }
    }

    func reset() {
        let now = Date().timeIntervalSince1970
        model = AdaptiveTouchModel()
        model.generation = now
        spans.forget()
        for i in gainCount.indices {
            gainCount[i] = 0
            gainHead[i] = 0
        }
        unsaved = 0
        unsavedWords = 0
        if case .file(let url) = storage {
            try? FileManager.default.removeItem(at: url)
        }
        summaryReporter(0, false)
        insightsReporter([])
        changed()
    }

    func offCenterInsights(maxCount: Int = 8) -> [KeyboardOffCenterInsight] {
        guard let geometry else { return [] }
        let c = model.contexts.firstIndex(where: { $0.geometry == geometry.key && ($0.inUse || $0.learning) })
            ?? model.contexts.firstIndex(where: { $0.geometry == geometry.key })
        guard let c else { return [] }
        let count = min(geometry.letters.count, AdaptiveTouchModel.slotLimit)
        let base = AdaptiveTouchModel.slotIndex(c, 0)
        var list: [(insight: KeyboardOffCenterInsight, mag: Float)] = []
        for s in 0..<count where !geometry.duplicated[s] {
            let st = model.slots[base + s]
            let dx = model.contexts[c].hasSnapshot ? st.snapX : st.meanX
            let dy = model.contexts[c].hasSnapshot ? st.snapY : st.meanY
            guard st.weight >= 4 else { continue }
            let mag = (dx * dx + dy * dy).squareRoot()
            guard mag >= 0.08 else { continue }
            let insight = KeyboardOffCenterInsight(
                key: String(geometry.letters[s]),
                dxPitch: dx,
                dyPitch: dy,
                direction: Self.describeDirection(dx: dx, dy: dy)
            )
            list.append((insight, mag))
        }
        list.sort { $0.mag > $1.mag }
        return Array(list.prefix(maxCount).map(\.insight))
    }

    private static func describeDirection(dx: Float, dy: Float) -> String {
        let horiz: String? = dx >= 0.06 ? "right" : (dx <= -0.06 ? "left" : nil)
        let vert: String? = dy >= 0.06 ? "low" : (dy <= -0.06 ? "high" : nil)
        switch (vert, horiz) {
        case ("low", "right"): return "Down-right"
        case ("low", "left"): return "Down-left"
        case ("high", "right"): return "Up-right"
        case ("high", "left"): return "Up-left"
        case (nil, "right"): return "Slightly right"
        case (nil, "left"): return "Slightly left"
        case ("low", nil): return "Slightly low"
        case ("high", nil): return "Slightly high"
        default: return "Centered"
        }
    }

    func recordTap(letter: Character, point: CGPoint, usable: Bool, layout: KeyboardPlaneLayout) {
        sync(layout: layout)
        guard let geometry,
              let s = String(letter).lowercased().first,
              let ascii = s.asciiValue, ascii >= 97, ascii <= 122 else {
            return
        }
        spans.typed(
            AdaptiveTouchTap(x: Float(point.x), y: Float(point.y), letter: s, usable: usable),
            geometry: geometry.key,
            now: clock()
        )
    }

    func willDelete(before: String?) {
        spans.willDelete(before: before)
    }

    func recordUndone() {
        spans.undone()
    }

    func recordKept(token: String, before: String?) {
        admit(spans.finish(token: token, corrected: nil, picked: nil, overCorrection: false, before: before, now: clock()))
    }

    func recordPicked(token: String, replacement: String, overCorrection: Bool, before: String?) {
        admit(spans.finish(token: token, picked: replacement, overCorrection: overCorrection, before: before, now: clock()))
    }

    func finishWord(token: String?, corrected: String?, before: String?) {
        admit(spans.finish(token: token, corrected: corrected, before: before, now: clock()))
    }

    func save() {
        applyResetIfNeeded()
        summaryReporter(totalAcceptedTaps, anyActive)
        insightsReporter(offCenterInsights())
        guard case .file(let url) = storage, unsaved > 0 else { return }
        unsaved = 0
        unsavedWords = 0
        guard let data = try? JSONEncoder().encode(model) else { return }
        let generation = model.generation
        let resetProvider = self.resetAtProvider
        Self.writerQueue.async {
            guard resetProvider() <= generation else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            Self.writeExcluded(data, to: url)
        }
    }

    nonisolated private static func writeExcluded(_ data: Data, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var dirURL = dir
        try? dirURL.setResourceValues(excluded)
        guard (try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else {
            return
        }
        var fileURL = url
        try? fileURL.setResourceValues(excluded)
    }

    // MARK: - Internal Admission & Regime Switching

    func admit(slot: Int, point: CGPoint, quality: Float) {
        guard let geometry, geometry.letters.indices.contains(slot) else { return }
        let frame = geometry.frames[slot]
        guard frame.width > 0, frame.height > 0,
              geometry.pitch.width > 0, geometry.pitch.height > 0 else {
            return
        }

        let px = (point.x - frame.midX) / geometry.pitch.width
        let py = (point.y - frame.midY) / geometry.pitch.height
        let dist = (px * px + py * py).squareRoot()
        guard px.isFinite, py.isFinite, dist <= Self.maxAdmitPitches else { return }

        let taper: Float = dist <= Self.huberFlatPitches
            ? 1
            : Float((Self.maxAdmitPitches - dist) / (Self.maxAdmitPitches - Self.huberFlatPitches))
        guard taper > 0 else { return }

        let sx = Float(DynamicKeyTargeting.sigmaX)
        let sy = Float(DynamicKeyTargeting.sigmaY)
        let rx = Float(px) * taper
        let ry = Float(py) * taper
        for c in model.contexts.indices where model.contexts[c].geometry == geometry.key && model.contexts[c].hasSnapshot {
            let o = model.offset(context: c, slot: slot)
            pushGain(
                x: (rx * o.x - 0.5 * o.x * o.x) / (sx * sx),
                y: (ry * o.y - 0.5 * o.y * o.y) / (sy * sy),
                context: c
            )
        }

        let learning = learningContext(for: geometry.key)
        if model.contexts[learning].sessionStamp != model.session {
            model.contexts[learning].sessionStamp = model.session
            if model.contexts[learning].sessions < .max {
                model.contexts[learning].sessions += 1
            }
        }
        model.add(
            context: learning,
            slot: slot,
            isRight: geometry.isRightZone[slot],
            x: Float(px),
            y: Float(py),
            weight: quality * taper
        )
        if quality >= Self.strongQuality {
            model.contexts[learning].strong &+= 1
        } else if quality >= Self.pickedQuality {
            model.contexts[learning].picked &+= 1
        } else {
            model.contexts[learning].weak &+= 1
        }

        let ctx = model.contexts[learning]
        if ctx.accepted >= UInt32(AdaptiveTouchModel.candidateTaps),
           ctx.sincePromotion >= UInt32(AdaptiveTouchModel.promotionEvery) {
            let wasInUse = ctx.inUse
            model.promote(context: learning, geometry: geometry)
            if wasInUse || model.contexts[learning].inUse { changed() }
        }
        unsaved += 1
        if unsaved >= Self.saveEveryTaps { save() }

        decideRegime(geometry: geometry.key)
    }

    private func admit(_ stood: [AdaptiveTouchSpans.Span]) {
        guard let geometry else { return }
        for span in stood where span.geometry == geometry.key && span.outcome != .corrected && span.labels.count >= 2 {
            if span.outcome == .typed || span.outcome == .kept {
                let word = String(span.labels)
                let valid = wordValidator?(word) ?? SwipeLexicon.shared.contains(word)
                guard valid else { continue }
            }
            var weak = 0
            var admittedAny = false
            for (i, tap) in span.taps.enumerated() where i < span.labels.count {
                let label = span.labels[i]
                if span.retyped, let erased = tap.erasedLetter, erased != tap.letter {
                    let at = tap.erasedPoint
                    if let slot = geometry.slot(for: label, near: at),
                       geometry.slot(at: at) != slot,
                       Self.pitches(at, geometry.frames[slot], geometry) <= Self.maxAdmitPitches {
                        admit(slot: slot, point: at, quality: Self.strongQuality)
                        admittedAny = true
                    }
                }
                guard tap.usable, let slot = geometry.slot(for: label, near: tap.point) else { continue }
                switch span.outcome {
                case .typed:
                    guard geometry.slot(at: tap.point) == slot, weak < 12 else { continue }
                    weak += 1
                    admit(slot: slot, point: tap.point, quality: Self.weakQuality)
                    admittedAny = true
                case .kept:
                    guard geometry.slot(at: tap.point) == slot else { continue }
                    admit(slot: slot, point: tap.point, quality: Self.strongQuality)
                    admittedAny = true
                case .picked:
                    admit(slot: slot, point: tap.point, quality: Self.pickedQuality)
                    admittedAny = true
                case .corrected:
                    break
                }
            }
            if admittedAny {
                unsavedWords += 1
                if unsavedWords >= Self.saveEveryWords { save() }
            }
        }
    }

    private func learningContext(for geometryKey: UInt64) -> Int {
        if let c = model.contexts.firstIndex(where: { $0.geometry == geometryKey && $0.learning }) {
            model.clock &+= 1
            model.contexts[c].lastUsed = model.clock
            return c
        }
        let isNew = model.context(geometry: geometryKey, regime: 0) == nil
        let c = model.ensureContext(geometry: geometryKey, regime: 0)
        if isNew { resetGains(c) }
        model.contexts[c].learning = true
        return c
    }

    private func decideRegime(geometry geometryKey: UInt64) {
        let regimes = model.contexts.indices.filter { model.contexts[$0].geometry == geometryKey }
        var didChange = false
        for c in regimes where model.contexts[c].inUse && (
            model.contexts[c].bimodal || (gainCount[c] >= Self.monitorMinimum && misfits(c, axis: Self.disengageAxis, total: Self.disengageGain))
        ) {
            model.contexts[c].inUse = false
            didChange = true
        }
        if let learning = regimes.first(where: { model.contexts[$0].learning }),
           model.contexts[learning].hasSnapshot,
           model.contexts[learning].accepted >= UInt32(AdaptiveTouchModel.activeTaps),
           model.contexts[learning].sessions >= UInt16(AdaptiveTouchModel.activeSessions),
           gainCount[learning] >= Self.monitorMinimum + 8,
           (model.contexts[learning].bimodal || (misfits(learning, axis: Self.switchAxis, total: Self.switchGain) && recentGain(learning) < 0)) {
            let regime: UInt8 = model.contexts[learning].regime == 0 ? 1 : 0
            let next: Int
            if let other = model.context(geometry: geometryKey, regime: regime) {
                if model.contexts[other].hasSnapshot,
                   !(gainCount[other] > 0 && recentGain(other) > 0 && !model.contexts[other].bimodal) {
                    model.clear(other)
                    model.contexts[other].geometry = geometryKey
                    model.contexts[other].regime = regime
                    model.clock &+= 1
                    model.contexts[other].lastUsed = model.clock
                    resetGains(other)
                }
                next = other
            } else {
                next = model.ensureContext(geometry: geometryKey, regime: regime)
                resetGains(next)
            }
            model.contexts[learning].learning = false
            model.contexts[next].learning = true
        }
        if !model.contexts.indices.contains(where: { model.contexts[$0].geometry == geometryKey && model.contexts[$0].inUse }) {
            let ready = model.contexts.indices.filter {
                guard model.contexts[$0].geometry == geometryKey,
                      model.contexts[$0].isActiveEligible,
                      gainCount[$0] >= Self.monitorMinimum else {
                    return false
                }
                let g = meanGain($0)
                return g.x + g.y >= Self.minEngageGain && min(g.x, g.y) > Self.engageAxis && recentGain($0) >= Self.minEngageGain
            }
            if let best = ready.max(by: { meanGain($0).x + meanGain($0).y < meanGain($1).x + meanGain($1).y }) {
                model.contexts[best].inUse = true
                for c in model.contexts.indices where model.contexts[c].geometry == geometryKey {
                    model.contexts[c].learning = c == best
                }
                didChange = true
            }
        }
        if didChange { changed() }
    }

    private func changed() {
        version &+= 1
        offsetsCache = nil
        summaryReporter(totalAcceptedTaps, anyActive)
        insightsReporter(offCenterInsights())
        onChange?()
    }

    private func pushGain(x: Float, y: Float, context c: Int) {
        let i = (c * Self.monitorWindow + gainHead[c]) * 2
        gains[i] = x
        gains[i + 1] = y
        gainHead[c] = (gainHead[c] + 1) % Self.monitorWindow
        gainCount[c] = min(Self.monitorWindow, gainCount[c] + 1)
    }

    private func misfits(_ c: Int, axis: Float, total: Float) -> Bool {
        let g = meanGain(c)
        return min(g.x, g.y) < axis || g.x + g.y < total
    }

    private func resetGains(_ c: Int) {
        gainCount[c] = 0
        gainHead[c] = 0
    }

    private func meanGain(_ c: Int) -> (x: Float, y: Float) {
        guard gainCount[c] > 0 else { return (0, 0) }
        var x: Float = 0
        var y: Float = 0
        for k in 0..<gainCount[c] {
            x += gains[(c * Self.monitorWindow + k) * 2]
            y += gains[(c * Self.monitorWindow + k) * 2 + 1]
        }
        return (x / Float(gainCount[c]), y / Float(gainCount[c]))
    }

    private func recentGain(_ c: Int) -> Float {
        let n = min(gainCount[c], Self.monitorWindow / 4)
        guard n > 0 else { return 0 }
        var total: Float = 0
        for offset in 1...n {
            let idx = (gainHead[c] - offset + Self.monitorWindow) % Self.monitorWindow
            let i = (c * Self.monitorWindow + idx) * 2
            total += gains[i] + gains[i + 1]
        }
        return total / Float(n)
    }

    private static func pitches(_ point: CGPoint, _ frame: CGRect, _ geometry: AdaptiveTouchGeometry) -> CGFloat {
        let x = (point.x - frame.midX) / geometry.pitch.width
        let y = (point.y - frame.midY) / geometry.pitch.height
        return (x * x + y * y).squareRoot()
    }
}
