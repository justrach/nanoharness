import UIKit
import XCTest
@testable import Harness

final class DuoKeyboardSpacingTests: XCTestCase {
    private let tolerance: CGFloat = 0.5 // Hex's measurements include fractional points.

    // Keep the scene screen separate from the narrower, centered extension view.
    private func layout(
        screen: CGSize, hostWidth: CGFloat, compact: Bool = false, isPad: Bool = false,
        page: KeyboardPage = .letters, numberRow: Bool = false
    ) -> KeyboardPlaneLayout {
        let height = KeyboardPlaneLayout.preferredHeight(
            isCompactHeight: compact,
            screenHeight: screen.height,
            isPad: isPad,
            showsNumberRow: numberRow,
            screenWidth: screen.width
        )
        return KeyboardPlaneLayout.build(
            size: CGSize(width: hostWidth, height: height),
            page: page,
            needsInputModeSwitchKey: true,
            returnKeyType: .default,
            isCompactHeight: compact,
            showsNumberRow: numberRow,
            screenHeight: screen.height,
            isPad: isPad,
            screenWidth: screen.width
        )
    }

    func testCoverMatchesScreenInsetAndNativeRowSpacing() throws {
        let screen = CGSize(width: 466, height: 678)
        let plane = layout(screen: screen, hostWidth: 452)
        let q = try XCTUnwrap(plane.key(for: .character("q"))).frame
        let w = try XCTUnwrap(plane.key(for: .character("w"))).frame
        let a = try XCTUnwrap(plane.key(for: .character("a"))).frame
        let hostInset = (screen.width - plane.size.width) / 2

        XCTAssertEqual(q.minX, 18.5 - hostInset, accuracy: tolerance)
        XCTAssertEqual(q.height, 45, accuracy: tolerance)
        XCTAssertEqual(a.minY - q.minY, 56, accuracy: tolerance)
        XCTAssertEqual(w.minX - q.maxX, 6, accuracy: tolerance)
        XCTAssertEqual(plane.keys.filter { $0.kind == .space }.count, 1)
    }

    func testUnfoldedTallStaysJoinedWithNativeRowSpacing() throws {
        let screen = CGSize(width: 669, height: 951)
        let plane = layout(screen: screen, hostWidth: 655)
        let q = try XCTUnwrap(plane.key(for: .character("q"))).frame
        let w = try XCTUnwrap(plane.key(for: .character("w"))).frame
        let a = try XCTUnwrap(plane.key(for: .character("a"))).frame
        let hostInset = (screen.width - plane.size.width) / 2

        XCTAssertEqual(q.minX, 19 - hostInset, accuracy: tolerance)
        XCTAssertEqual(q.height, 49.6, accuracy: tolerance)
        XCTAssertEqual(a.minY - q.minY, 63.7, accuracy: tolerance)
        XCTAssertEqual(w.minX - q.maxX, 9, accuracy: tolerance)
        XCTAssertEqual(plane.keys.filter { $0.kind == .space }.count, 1)
        // Probe just off the seam between t and y, not its exact floating-point boundary.
        XCTAssertNotNil(plane.key(at: CGPoint(x: plane.size.width / 2 - 1, y: q.midY)))
    }

    func testUnfoldedWideMatchesSplitSpacingWithDeadCenterAndTwoSpaceBars() throws {
        let plane = layout(screen: CGSize(width: 951, height: 669), hostWidth: 801)
        let q = try XCTUnwrap(plane.key(for: .character("q"))).frame
        let w = try XCTUnwrap(plane.key(for: .character("w"))).frame
        let a = try XCTUnwrap(plane.key(for: .character("a"))).frame
        let t = try XCTUnwrap(plane.key(for: .character("t"))).frame
        let y = try XCTUnwrap(plane.key(for: .character("y"))).frame
        let middle = plane.size.width / 2

        XCTAssertEqual(q.minX, 11, accuracy: tolerance) // 86 pt from the screen edge, less the host's 75 pt.
        XCTAssertEqual(q.width, 46.3, accuracy: tolerance)
        XCTAssertEqual(w.minX - q.minX, 57, accuracy: tolerance)
        XCTAssertEqual(q.height, 41.7, accuracy: tolerance)
        XCTAssertEqual(a.minY - q.minY, 55.1, accuracy: tolerance)
        XCTAssertLessThan(t.maxX, middle)
        XCTAssertGreaterThan(y.minX, middle)
        XCTAssertGreaterThan(y.minX - t.maxX, w.minX - q.maxX)
        XCTAssertEqual(plane.key(at: CGPoint(x: t.midX, y: t.midY))?.kind, .character("t"))
        XCTAssertEqual(plane.key(at: CGPoint(x: y.midX, y: y.midY))?.kind, .character("y"))

        for row in 0...3 {
            let key = try XCTUnwrap(plane.keys.first { $0.row == row })
            for x in [middle - 20, middle, middle + 20] {
                XCTAssertNil(plane.key(at: CGPoint(x: x, y: key.frame.midY)), "Row \(row) center must not type at x=\(x)")
            }
        }

        let spaces = plane.keys.filter { $0.kind == .space }.sorted { $0.frame.minX < $1.frame.minX }
        guard spaces.count == 2 else { return XCTFail("Expected one space bar per half, got \(spaces.count)") }
        XCTAssertLessThan(spaces[0].frame.maxX, middle)
        XCTAssertGreaterThan(spaces[1].frame.minX, middle)
        for space in spaces {
            XCTAssertGreaterThanOrEqual(space.frame.width, 46.3 - tolerance)
            XCTAssertEqual(plane.key(at: CGPoint(x: space.frame.midX, y: space.frame.midY)), space)
        }
    }

    func testNumberRowKeepsBaseGeometryAndChangesBandByPage() throws {
        let fixtures: [(name: String, screen: CGSize, hostWidth: CGFloat, split: Bool)] = [
            ("Duo cover", CGSize(width: 466, height: 678), 452, false),
            ("Duo inner wide", CGSize(width: 951, height: 669), 801, true),
            ("Duo inner tall", CGSize(width: 669, height: 951), 655, false),
            ("iPhone", CGSize(width: 402, height: 874), 402, false),
        ]
        let digits = "1234567890".map { String($0) }
        for fixture in fixtures {
            let base = layout(screen: fixture.screen, hostWidth: fixture.hostWidth)
            let enabledLetters = layout(screen: fixture.screen, hostWidth: fixture.hostWidth, numberRow: true)
            // The band adds height once, above the four base rows, not on each page switch.
            let bandHeight = enabledLetters.size.height - base.size.height
            XCTAssertGreaterThan(bandHeight, 0, fixture.name)
            for page in [KeyboardPage.letters, .numbers, .symbols] {
                let context = "\(fixture.name), \(page)"
                let plane = layout(screen: fixture.screen, hostWidth: fixture.hostWidth, page: page, numberRow: true)
                let band = plane.keys.filter(\.isNumberRow).sorted { $0.frame.minX < $1.frame.minX }
                let expectedBand = page == .numbers ? FullKeyboardModel.symbolRows[0] : digits
                XCTAssertEqual(band.compactMap(\.character), expectedBand, context)
                let displayedDigits = plane.keys.compactMap(\.character).filter { digits.contains($0) }
                XCTAssertEqual(displayedDigits.sorted(), digits.sorted(), "\(context): each digit must appear once")
                for key in band {
                    XCTAssertEqual(plane.key(at: CGPoint(x: key.frame.midX, y: key.frame.midY)), key, context)
                }

                for row in 0...3 {
                    let expected = try XCTUnwrap(base.keys.first { $0.row == row }).frame
                    let expectedY = expected.minY + bandHeight
                    let keys = plane.keys.filter { !$0.isNumberRow && $0.row == row }
                    let rowContext = "\(context), row \(row)"
                    XCTAssertFalse(keys.isEmpty, rowContext)
                    if row == 0 {
                        XCTAssertTrue(band.allSatisfy { $0.frame.maxY <= expectedY }, "\(context): band must sit above row 0")
                    }
                    for key in keys {
                        XCTAssertEqual(key.frame.minY, expectedY, accuracy: tolerance, rowContext)
                        XCTAssertEqual(key.frame.height, expected.height, accuracy: tolerance, rowContext)
                    }
                }
                if fixture.split {
                    let middle = plane.size.width / 2
                    for y in Set(plane.keys.map { $0.frame.midY }) {
                        for x in [middle - 20, middle, middle + 20] {
                            XCTAssertNil(plane.key(at: CGPoint(x: x, y: y)), "\(context), split gap at (\(x), \(y))")
                        }
                    }
                }
            }
        }
    }

    func testWideHostDoesNotSplitAnIPadOrRegularPhone() throws {
        let cases: [(name: String, screen: CGSize, compact: Bool, isPad: Bool)] = [
            // Use the Duo screen dimensions on a synthetic iPad to exercise the idiom guard.
            ("iPad", CGSize(width: 951, height: 669), false, true),
            ("Max-class iPhone in landscape", CGSize(width: 956, height: 440), true, false),
        ]
        for fixture in cases {
            let plane = layout(screen: fixture.screen, hostWidth: 801, compact: fixture.compact, isPad: fixture.isPad)
            let q = try XCTUnwrap(plane.key(for: .character("q"))).frame
            XCTAssertEqual(plane.keys.filter { $0.kind == .space }.count, 1, fixture.name)
            XCTAssertNotNil(plane.key(at: CGPoint(x: plane.size.width / 2 - 1, y: q.midY)), fixture.name)
        }
    }
}
