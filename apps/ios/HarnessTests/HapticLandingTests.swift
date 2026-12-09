import XCTest
@testable import Harness

/// What the shared vector (ParityTests.testHapticLandingsMatchTheSharedVector) can't say: NaN, target lists
/// that shrink under the value, a long random walk, the sliders' level drag, and the haptics switch.
/// After nanoui's src/basics/tests_detents.zig.
@MainActor
final class HapticLandingTests: XCTestCase {
    private let thirds: [Float] = [1.0 / 3.0, 0.5, 2.0 / 3.0]
    private let snap = HapticLanding.Detents.Options(radius: 0.03, hysteresis: 0.01)

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: Haptics.storageKey)
        super.tearDown()
    }

    /// Feeds `values` as one drag (the first is where it starts) and answers what each frame fired.
    private func drag(_ d: inout HapticLanding.Detents, _ targets: [Float],
                      _ o: HapticLanding.Detents.Options, _ values: [Float]) -> [Int?] {
        d.reset()
        return values.map { d.update($0, targets: targets, options: o, input: .drag) }
    }

    // MARK: Detents

    func testCrossingToANeighbourOnTheirMidpointDoesNotFlicker() {
        let close: [Float] = [0.0, 0.05]
        var d = HapticLanding.Detents()
        // The radii overlap between 0.02 and 0.03; the midpoint is 0.025. 0.026 and 0.024 are on it, neither
        // clearly nearer. 0.04 is nearer the second by more than the hysteresis.
        XCTAssertEqual(drag(&d, close, snap, [-0.1, 0.0, 0.02, 0.026, 0.024, 0.04, 0.05]),
                       [nil, 0, nil, nil, nil, 1, nil])
        // And back: the first fires once, when it is clearly nearer again.
        XCTAssertNil(d.update(0.025, targets: close, options: snap, input: .drag))
        XCTAssertEqual(d.update(0.01, targets: close, options: snap, input: .drag), 0)
        XCTAssertNil(d.update(0.0, targets: close, options: snap, input: .drag))
    }

    func testJitterAcrossAnEdgeStaysQuietUntilTheValueReallyLeaves() {
        var d = HapticLanding.Detents()
        // The edge is 0.47; 0.465 is past it but inside the release band (0.46).
        XCTAssertEqual(drag(&d, thirds, snap, [0.44, 0.471, 0.469, 0.471, 0.465, 0.4705, 0.461, 0.472]),
                       [nil, 1, nil, nil, nil, nil, nil, nil])
        XCTAssertNil(d.update(0.459, targets: thirds, options: snap, input: .drag))
        XCTAssertNil(d.at)
        XCTAssertEqual(d.update(0.471, targets: thirds, options: snap, input: .drag), 1)
    }

    func testNoTargetsFewerTargetsAndNaNAreQuiet() {
        var d = HapticLanding.Detents()
        d.reset()
        XCTAssertNil(d.update(0.5, targets: [], options: snap, input: .drag))
        XCTAssertEqual(d.update(0.5, targets: thirds, options: snap, input: .drag), 1)
        // The target list shrank under the value: no out-of-range index.
        XCTAssertNil(d.update(0.5, targets: Array(thirds[0..<1]), options: snap, input: .drag))
        XCTAssertNil(d.at)
        XCTAssertEqual(d.update(0.5, targets: thirds, options: snap, input: .drag), 1)
        // NaN is no value near any target: it leaves.
        XCTAssertNil(d.update(.nan, targets: thirds, options: snap, input: .drag))
        XCTAssertNil(d.at)
    }

    func testAStaleIndexPastTheEndOfANewListIsWorkedOutAgain() {
        let three: [Float] = [0.25, 0.5, 0.75]
        let o = HapticLanding.Detents.Options(radius: 0.0625, hysteresis: 0.03125)
        var d = HapticLanding.Detents()
        XCTAssertEqual(drag(&d, three, o, [0.125, 0.75]), [nil, 2])
        // The middle target went away: 0.75 is now target 1, a different place than before.
        XCTAssertEqual(d.update(0.75, targets: [0.25, 0.75], options: o, input: .drag), 1)
        XCTAssertEqual(d.at, 1)
        XCTAssertNil(d.update(0.75, targets: [0.25, 0.75], options: o, input: .drag))
    }

    func testAStaleTargetFromAnOldDragDoesNotMakeANewStartFire() {
        var d = HapticLanding.Detents()
        d.at = 0
        d.seen = true
        d.reset()
        XCTAssertNil(d.at)
        XCTAssertNil(d.update(0.5, targets: thirds, options: snap, input: .drag))
        XCTAssertEqual(d.at, 1)
    }

    /// A tiny seeded generator (SplitMix64), so the walk is the same every run.
    private struct Seeded {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
    }

    func testARandomWalkFiresOnlyOnAnEntryAndOnEveryCleanOne() {
        var rng = Seeded(state: 0x5EED)
        var d = HapticLanding.Detents()
        d.reset()
        var v: Float = 0.2
        _ = d.update(v, targets: thirds, options: snap, input: .drag)
        // Since each target last fired, has the value been past its band?
        var left = [true, true, true]
        var fires = 0
        for _ in 0..<20_000 {
            let before = d.at
            v = min(max(v + (rng.unit() - 0.5) * 0.02, 0), 1)
            let got = d.update(v, targets: thirds, options: snap, input: .drag)
            if let j = got {
                fires += 1
                // The thirds' bands don't overlap: a repeat needs a real exit.
                XCTAssertTrue(left[j], "fired \(j) again at \(v) without leaving")
                XCTAssertNotEqual(before, j)
                left[j] = false
            }
            for (i, t) in thirds.enumerated() where abs(v - t) > snap.radius + snap.hysteresis { left[i] = true }
            // A clean entry: in no band before, now within a radius of exactly one target.
            if before == nil, thirds.filter({ abs(v - $0) <= snap.radius }).count == 1 {
                XCTAssertNotNil(got, "entered at \(v) without a landing")
            }
        }
        XCTAssertGreaterThan(fires, 10)
    }

    // MARK: Steps

    func testStepsNaNKeepsTheSlotAndNeverFires() {
        let edges: [Float] = [50, 150]
        var s = HapticLanding.Steps()
        s.reset()
        XCTAssertNil(s.update(10, edges: edges, hysteresis: 4, input: .drag))
        XCTAssertEqual(s.update(100, edges: edges, hysteresis: 4, input: .drag), 1)
        XCTAssertNil(s.update(.nan, edges: edges, hysteresis: 4, input: .drag))
        XCTAssertEqual(s.at, 1)
        XCTAssertNil(s.update(120, edges: edges, hysteresis: 4, input: .drag), "NaN was no exit")
        // NaN as a drag's first value is no slot, but it is still the drag's start: the next value lands.
        s.reset()
        XCTAssertNil(s.update(.nan, edges: edges, hysteresis: 4, input: .drag))
        XCTAssertNil(s.at)
        XCTAssertEqual(s.update(200, edges: edges, hysteresis: 4, input: .drag), 2)
    }

    func testFewerEdgesUnderTheValueAreNoOutOfRangeSlot() {
        let edges: [Float] = [50, 150, 250]
        var s = HapticLanding.Steps()
        s.reset()
        _ = s.update(300, edges: edges, hysteresis: 4, input: .drag)
        XCTAssertEqual(s.at, 3)
        XCTAssertNil(s.update(300, edges: Array(edges[0..<2]), hysteresis: 4, input: .other))
        XCTAssertEqual(s.at, 2)
        // No edges at all: one slot, 0, and moving into it is a landing like any other.
        XCTAssertEqual(s.update(300, edges: [], hysteresis: 4, input: .drag), 0)
        XCTAssertEqual(s.at, 0)
    }

    func testTheStepBandHoldsBelowTheSlotToo() {
        // In slot 1 (50..<150): down to 46 is still in it, 45.5 is out.
        let edges: [Float] = [50, 150]
        var s = HapticLanding.Steps()
        s.reset()
        _ = s.update(100, edges: edges, hysteresis: 4, input: .drag)
        XCTAssertNil(s.update(46, edges: edges, hysteresis: 4, input: .drag))
        XCTAssertEqual(s.at, 1)
        XCTAssertEqual(s.update(45.5, edges: edges, hysteresis: 4, input: .drag), 0)
        // Slot 0 ends at 54, so 154 is two slots up at once; slot 2's band reaches down to 146.
        XCTAssertEqual(s.update(154, edges: edges, hysteresis: 4, input: .drag), 2)
        XCTAssertNil(s.update(146.5, edges: edges, hysteresis: 4, input: .drag))
        XCTAssertEqual(s.at, 2)
    }

    // MARK: Zones

    func testTheZoneBandHoldsOnEveryEdge() {
        let zones = [HapticLanding.Rect(x: 0, y: 560, w: 560, h: 200)]
        var z = HapticLanding.Zones()
        z.reset()
        _ = z.update(.init(x: 300, y: 300), rects: zones, hysteresis: 6, input: .drag)
        XCTAssertEqual(z.update(.init(x: 300, y: 561), rects: zones, hysteresis: 6, input: .drag), 0)
        for y: Float in [557, 562, 555, 762, 765] {
            XCTAssertNil(z.update(.init(x: 300, y: y), rects: zones, hysteresis: 6, input: .drag), "y \(y)")
        }
        for x: Float in [-5, 565] {
            XCTAssertNil(z.update(.init(x: x, y: 600), rects: zones, hysteresis: 6, input: .drag), "x \(x)")
        }
        XCTAssertEqual(z.at, 0)
        // A rect's far edges are outside it: entering at x = 560 is no landing.
        z.reset()
        _ = z.update(.init(x: 300, y: 300), rects: zones, hysteresis: 6, input: .drag)
        XCTAssertNil(z.update(.init(x: 560, y: 600), rects: zones, hysteresis: 6, input: .drag))
        XCTAssertNil(z.update(.init(x: 300, y: 760), rects: zones, hysteresis: 6, input: .drag))
        XCTAssertEqual(z.update(.init(x: 0, y: 560), rects: zones, hysteresis: 6, input: .drag), 0)
    }

    func testFewerZonesOrNaNAreNoZone() {
        let zones = [HapticLanding.Rect(x: 0, y: 0, w: 10, h: 10), HapticLanding.Rect(x: 20, y: 0, w: 10, h: 10)]
        var z = HapticLanding.Zones()
        z.reset()
        _ = z.update(.init(x: 25, y: 5), rects: zones, hysteresis: 2, input: .drag)
        XCTAssertEqual(z.at, 1)
        XCTAssertNil(z.update(.init(x: 25, y: 5), rects: Array(zones[0..<1]), hysteresis: 2, input: .drag))
        XCTAssertNil(z.at)
        XCTAssertEqual(z.update(.init(x: 5, y: 5), rects: zones, hysteresis: 2, input: .drag), 0)
        XCTAssertNil(z.update(.init(x: .nan, y: 5), rects: zones, hysteresis: 2, input: .drag))
        XCTAssertNil(z.at)
        XCTAssertEqual(z.update(.init(x: 5, y: 5), rects: zones, hysteresis: 2, input: .drag), 0)
    }

    // MARK: A slider's levels (ReasoningTrack, the setup's effort dial and autonomy ruler)

    private let six: [Float] = [0, 60, 120, 180, 240, 300]

    func testLevelEdgesSitHalfwayBetweenLevels() {
        XCTAssertEqual(HapticLanding.LevelDrag.edges(between: six), [30, 90, 150, 210, 270])
        XCTAssertEqual(HapticLanding.LevelDrag.edges(between: [135, 270, 405]), [202.5, 337.5])
        XCTAssertEqual(HapticLanding.LevelDrag.edges(between: [7]), [])
        XCTAssertEqual(HapticLanding.LevelDrag.edges(between: []), [])
    }

    func testTheReasoningSlidersLevelsSitWhereItDrawsTheirDots() {
        XCTAssertEqual(ReasoningSlider.positions(count: 6, width: 300), six)
        XCTAssertEqual(ReasoningSlider.positions(count: 1, width: 300), [0])
        XCTAssertEqual(ReasoningSlider.positions(count: 0, width: 300), [])
        XCTAssertEqual(ReasoningSlider.landingHysteresis, 4)
    }

    func testTouchingTheThumbsOwnLevelIsQuietAndTouchingAnotherLands() {
        var l = HapticLanding.LevelDrag()
        l.begin(at: 120, positions: six, hysteresis: 4)
        XCTAssertEqual(l.level, 2)
        XCTAssertNil(l.drag(to: 128, positions: six, hysteresis: 4), "the finger came down on the thumb's level")
        XCTAssertNil(l.drag(to: 112, positions: six, hysteresis: 4))
        l.begin(at: 120, positions: six, hysteresis: 4)
        XCTAssertEqual(l.drag(to: 295, positions: six, hysteresis: 4), 5, "the finger came down on another level")
        XCTAssertEqual(l.level, 5)
        XCTAssertNil(l.drag(to: 300, positions: six, hysteresis: 4))
    }

    func testASweepLandsOnEachLevelOnce() {
        var l = HapticLanding.LevelDrag()
        l.begin(at: 0, positions: six, hysteresis: 4)
        var fired: [Int] = []
        for x in stride(from: Float(-20), through: 320, by: 2) {
            if let j = l.drag(to: x, positions: six, hysteresis: 4) { fired.append(j) }
        }
        XCTAssertEqual(fired, [1, 2, 3, 4, 5])
        for x in stride(from: Float(320), through: -20, by: -2) {
            if let j = l.drag(to: x, positions: six, hysteresis: 4) { fired.append(j) }
        }
        XCTAssertEqual(fired, [1, 2, 3, 4, 5, 4, 3, 2, 1, 0])
    }

    func testJitterOnAMidpointHoldsTheLevelShown() {
        var l = HapticLanding.LevelDrag()
        l.begin(at: 0, positions: six, hysteresis: 4)
        for x: Float in [20, 31, 29, 33.5, 27, 33] {
            XCTAssertNil(l.drag(to: x, positions: six, hysteresis: 4), "x \(x)")
            XCTAssertEqual(l.level, 0, "x \(x)")
        }
        XCTAssertEqual(l.drag(to: 34, positions: six, hysteresis: 4), 1)
        XCTAssertNil(l.drag(to: 27, positions: six, hysteresis: 4))
        XCTAssertEqual(l.level, 1)
    }

    func testAMidpointBelongsToTheDeeperLevelAsTheSliderRounds() {
        var l = HapticLanding.LevelDrag()
        l.begin(at: 30, positions: six, hysteresis: 4)
        XCTAssertEqual(l.level, 1)
        XCTAssertEqual(l.level, ReasoningSlider.nearestIndex(0.1, count: 6), "the same level the slider settles on")
        // Past either end the value is on the end level.
        l.begin(at: 0, positions: six, hysteresis: 4)
        XCTAssertNil(l.drag(to: -500, positions: six, hysteresis: 4))
        XCTAssertEqual(l.drag(to: 900, positions: six, hysteresis: 4), 5)
    }

    func testADragNeverBegunDoesNotFireItsFirstValue() {
        var l = HapticLanding.LevelDrag()
        XCTAssertNil(l.drag(to: 300, positions: six, hysteresis: 4))
        XCTAssertEqual(l.level, 5)
        XCTAssertEqual(l.drag(to: 0, positions: six, hysteresis: 4), 0)
    }

    // MARK: The haptics switch

    func testHapticsAreOnUntilSwitchedOff() {
        UserDefaults.standard.removeObject(forKey: Haptics.storageKey)
        XCTAssertTrue(Haptics.enabled, "on by default, like the desktop's")
        for meaning in Haptics.Meaning.allCases { XCTAssertTrue(Haptics.perform(meaning)) }
        Haptics.enabled = false
        XCTAssertFalse(UserDefaults.standard.bool(forKey: Haptics.storageKey))
        XCTAssertNotNil(UserDefaults.standard.object(forKey: Haptics.storageKey), "off is saved, not just absent")
        XCTAssertFalse(Haptics.enabled)
        for meaning in Haptics.Meaning.allCases { XCTAssertFalse(Haptics.perform(meaning), "\(meaning)") }
        Haptics.prepare()  // a no-op while off; must not crash
        Haptics.enabled = true
        XCTAssertTrue(Haptics.enabled)
        XCTAssertTrue(Haptics.perform(.alignment))
    }

    func testEachMeaningPlaysNanouisGenerator() {
        XCTAssertEqual(Haptics.generator(for: .alignment), .impact(.rigid))
        XCTAssertEqual(Haptics.generator(for: .levelChange), .selection)
        XCTAssertEqual(Haptics.generator(for: .generic), .impact(.light))
    }
}
