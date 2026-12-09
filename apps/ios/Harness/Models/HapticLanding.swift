// When a drag has landed somewhere, so a haptic (`Haptics.perform`) plays once as it lands and not on every frame
// it rests there. A port of nanoui's src/basics/detents.zig; both run apps/parity/vectors/haptic-landings.json.
// Three shapes of landing, all fed the dragged value every frame:
//
// - `Detents`: a value near one of a list of snap targets (a slider's ends, a guide).
// - `Steps`: a value crossing into slot N of a row split at edges (a stepped slider, an item reordered across its
//   neighbours).
// - `Zones`: a point inside one of a list of drop targets.
//
// Each answers "fire now" exactly once per entry: not while resting, not again until the value has left by
// `hysteresis` more than it took to enter (so a finger jittering on an edge stays quiet), and never when the
// frame's input is not a drag (a programmatic move, an accessibility adjustment, a spring settling). The first
// value after `reset` is where the drag starts, not a landing. Values are `Float`, as nanoui's `f32`, so every
// edge in the shared vector lands the same on both sides.

enum HapticLanding {
    /// What the value is doing this frame. Only a drag lands.
    enum Input { case drag, other }

    struct Point: Equatable {
        var x: Float
        var y: Float
    }

    /// A drop target: `x`, `y` its top-left corner. It holds points on its top and left edges, not its far ones.
    struct Rect: Equatable {
        var x: Float
        var y: Float
        var w: Float
        var h: Float

        func contains(_ p: Point) -> Bool { p.x >= x && p.y >= y && p.x < x + w && p.y < y + h }
    }

    /// Snap targets on one axis: target `i` holds values within `radius` of `targets[i]`.
    struct Detents: Equatable {
        struct Options: Equatable {
            /// How near a target counts as on it.
            var radius: Float
            /// How much farther than `radius` the value must go to leave.
            var hysteresis: Float = 0
        }

        /// The target the value is in, or nil.
        var at: Int?
        /// A value has been seen since `reset`: the first is never a landing.
        var seen = false

        /// A new drag (or new targets): forget where the value was.
        mutating func reset() { self = Detents() }

        /// This frame's value. Answers the target just landed on, if any.
        mutating func update(_ value: Float, targets: [Float], options: Options, input: Input) -> Int? {
            let was = at
            at = Self.inside(was, value, targets, options)
            return landed(&seen, was, at, input)
        }

        private static func inside(_ at: Int?, _ v: Float, _ targets: [Float], _ o: Options) -> Int? {
            if let i = at, i < targets.count {
                let di = abs(v - targets[i])
                // Still within the release band: kept, unless a neighbour the value has entered is clearly nearer
                // (by the hysteresis, or by half their distance where they are closer than that).
                if di <= o.radius + o.hysteresis {
                    if let j = nearest(v, targets, o.radius), j != i {
                        let margin = Float.minimum(o.hysteresis, abs(targets[i] - targets[j]) / 2)
                        if abs(v - targets[j]) + margin < di { return j }
                    }
                    return i
                }
            }
            return nearest(v, targets, o.radius)
        }

        /// The target within `radius` nearest `v`; on a tie, the first. NaN is near nothing.
        private static func nearest(_ v: Float, _ targets: [Float], _ radius: Float) -> Int? {
            var best: Int?
            var bestDistance: Float = 0
            for (j, t) in targets.enumerated() {
                let dj = abs(v - t)
                if !(dj <= radius) { continue }
                if best == nil || dj < bestDistance {
                    best = j
                    bestDistance = dj
                }
            }
            return best
        }
    }

    /// Slots along one axis split at ascending `edges`: slot 0 lies below `edges[0]`, slot `k` between
    /// `edges[k-1]` and `edges[k]`, and slot `edges.count` above the last. An edge belongs to the slot above it.
    struct Steps: Equatable {
        /// The slot the value is in, or nil before the first value.
        var at: Int?
        var seen = false

        mutating func reset() { self = Steps() }

        /// This frame's value. Answers the slot just crossed into, if any. Show `at` as the slot, so the picture
        /// and the tap change together.
        mutating func update(_ value: Float, edges: [Float], hysteresis: Float, input: Input) -> Int? {
            let was = at
            at = Self.slot(was, value, edges, hysteresis)
            return landed(&seen, was, at, input)
        }

        private static func slot(_ at: Int?, _ v: Float, _ edges: [Float], _ h: Float) -> Int? {
            if v.isNaN { return at }
            if let k = at, k <= edges.count {
                let lo = k == 0 ? -Float.infinity : edges[k - 1] - h
                let hi = k == edges.count ? Float.infinity : edges[k] + h
                if v >= lo && v < hi { return k }
            }
            var k = 0
            while k < edges.count && v >= edges[k] { k += 1 }
            return k
        }
    }

    /// Drop targets: zone `i` holds points inside `rects[i]`; the zone a point is in holds it until it is
    /// `hysteresis` outside.
    struct Zones: Equatable {
        var at: Int?
        var seen = false

        mutating func reset() { self = Zones() }

        /// This frame's point. Answers the zone just entered, if any.
        mutating func update(_ point: Point, rects: [Rect], hysteresis: Float, input: Input) -> Int? {
            let was = at
            at = Self.zone(was, point, rects, hysteresis)
            return landed(&seen, was, at, input)
        }

        private static func zone(_ at: Int?, _ p: Point, _ rects: [Rect], _ h: Float) -> Int? {
            if let i = at, i < rects.count {
                let r = rects[i]
                let grown = Rect(x: r.x - h, y: r.y - h, w: r.w + 2 * h, h: r.h + 2 * h)
                if grown.contains(p) { return i }
            }
            return rects.firstIndex { $0.contains(p) }
        }
    }

    /// A slider whose thumb rests on levels at ascending `positions`: `Steps` split halfway between neighbours,
    /// so a midpoint belongs to the deeper level, as `ReasoningSlider.nearestIndex` rounds.
    struct LevelDrag: Equatable {
        private var steps = Steps()

        /// The level the value is on, held by the hysteresis past each midpoint. Show this one.
        var level: Int? { steps.at }

        static func edges(between positions: [Float]) -> [Float] {
            zip(positions, positions.dropFirst()).map { ($0 + $1) / 2 }
        }

        /// A finger came down: the thumb is at `position`, so the first touch moves it from there, and touching
        /// another level lands on it while touching the thumb's own level is quiet.
        mutating func begin(at position: Float, positions: [Float], hysteresis: Float) {
            steps.reset()
            _ = steps.update(position, edges: Self.edges(between: positions), hysteresis: hysteresis, input: .other)
        }

        /// This frame of the drag. Answers the level just landed on, if any.
        mutating func drag(to value: Float, positions: [Float], hysteresis: Float) -> Int? {
            steps.update(value, edges: Self.edges(between: positions), hysteresis: hysteresis, input: .drag)
        }
    }
}

/// Fire when a drag frame finds the value somewhere it wasn't, the first value after a reset aside.
private func landed(_ seen: inout Bool, _ was: Int?, _ now: Int?, _ input: HapticLanding.Input) -> Int? {
    let first = !seen
    seen = true
    if first || input != .drag { return nil }
    guard let j = now else { return nil }
    if was == j { return nil }
    return j
}
