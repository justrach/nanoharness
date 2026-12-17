import UIKit
import XCTest
@testable import Harness

final class KeyboardSpacingTests: XCTestCase {
    // docs/screenshots/mobile-polish/multiline-keyboard.png at 3×, without the system footer.
    private let portrait = CGSize(width: 402, height: 257) // 44 + 8 + 4 × 43 + 3 × 11

    private func layout(size: CGSize, compact: Bool = false, numberRow: Bool = false) -> KeyboardPlaneLayout {
        KeyboardPlaneLayout.build(
            size: size,
            page: .letters,
            needsInputModeSwitchKey: false,
            returnKeyType: .default,
            isCompactHeight: compact,
            showsNumberRow: numberRow
        )
    }

    func testPortraitMatchesNativeSpacingAndKeepsGapsTappable() throws {
        let plane = layout(size: portrait)
        let q = try XCTUnwrap(plane.key(for: .character("q"))).frame
        let w = try XCTUnwrap(plane.key(for: .character("w"))).frame
        let p = try XCTUnwrap(plane.key(for: .character("p"))).frame
        let a = try XCTUnwrap(plane.key(for: .character("a"))).frame
        let shift = try XCTUnwrap(plane.key(for: .shift)).frame
        let delete = try XCTUnwrap(plane.key(for: .delete)).frame
        let numbers = try XCTUnwrap(plane.key(for: .pageToggle)).frame
        let space = try XCTUnwrap(plane.key(for: .space)).frame
        let enter = try XCTUnwrap(plane.key(for: .return)).frame

        let pitch: CGFloat = 39.5
        let columnGap: CGFloat = 6
        XCTAssertEqual(plane.stripFrame.height, 44, accuracy: 0.01)
        XCTAssertEqual(plane.keyPitch.width, pitch, accuracy: 0.01)
        XCTAssertEqual(plane.keyPitch.height, 54, accuracy: 0.01)
        for frame in [q, shift, numbers] {
            XCTAssertEqual(frame.minX, 6.5, accuracy: 0.01)
        }
        for frame in [p, delete, enter] {
            XCTAssertEqual(portrait.width - frame.maxX, 6.5, accuracy: 0.01)
        }
        for (row, frame) in [q, a, shift, space].enumerated() {
            XCTAssertEqual(frame.minY, 52 + CGFloat(row) * 54, accuracy: 0.01)
            XCTAssertEqual(frame.height, 43, accuracy: 0.01)
        }
        XCTAssertEqual(w.minX - q.maxX, columnGap, accuracy: 0.01)
        XCTAssertEqual(space.minX - numbers.maxX, columnGap, accuracy: 0.01)
        XCTAssertEqual(enter.minX - space.maxX, columnGap, accuracy: 0.01)
        XCTAssertEqual(numbers.width, 2.5 * pitch - columnGap, accuracy: 0.01)
        XCTAssertEqual(enter.width, 2.5 * pitch - columnGap, accuracy: 0.01)
        XCTAssertEqual(space.width, 5 * pitch - columnGap, accuracy: 0.01)
        XCTAssertEqual(space.midX, portrait.width / 2, accuracy: 0.01)
        XCTAssertEqual(shift.width, 45, accuracy: 0.5)
        XCTAssertEqual(delete.width, 45, accuracy: 0.5)

        let columnSeam = (q.maxX + w.minX) / 2
        let rowSeam = (q.maxY + a.minY) / 2
        let taps: [(CGPoint, KeyboardKeyKind)] = [
            (CGPoint(x: columnSeam - 1, y: q.midY), .character("q")),
            (CGPoint(x: columnSeam + 1, y: q.midY), .character("w")),
            (CGPoint(x: q.midX, y: rowSeam - 1), .character("q")),
            (CGPoint(x: q.midX, y: rowSeam + 1), .character("a")),
            (CGPoint(x: 0.25, y: 44.25), .character("q")),
            (CGPoint(x: portrait.width - 0.25, y: 44.25), .character("p")),
            (CGPoint(x: 0.25, y: portrait.height - 0.25), .pageToggle),
            (CGPoint(x: portrait.width - 0.25, y: portrait.height - 0.25), .return),
        ]
        for (point, kind) in taps {
            XCTAssertEqual(plane.key(at: point)?.kind, kind, "Tap at \(point)")
        }
        XCTAssertNil(plane.key(at: CGPoint(x: -0.25, y: q.midY)))
        XCTAssertNil(plane.key(at: CGPoint(x: portrait.width + 0.25, y: p.midY)))
        XCTAssertNil(plane.key(at: CGPoint(x: q.midX, y: 43.75)))
        XCTAssertNil(plane.key(at: CGPoint(x: space.midX, y: portrait.height + 0.25)))
    }

    func testNumberRowPreservesBaseFramesAndLandscapeUsesNativeGaps() throws {
        let base = layout(size: portrait)
        let taller = layout(size: CGSize(width: portrait.width, height: portrait.height + 45), numberRow: true)
        XCTAssertEqual(taller.keys.filter(\.isNumberRow).count, 10)
        XCTAssertEqual(taller.keys.filter { !$0.isNumberRow }.count, base.keys.count)
        for key in base.keys {
            let frame = try XCTUnwrap(taller.key(for: key.kind)).frame
            XCTAssertEqual(frame.minX, key.frame.minX, accuracy: 0.01, "\(key.kind)")
            XCTAssertEqual(frame.width, key.frame.width, accuracy: 0.01, "\(key.kind)")
            XCTAssertEqual(frame.height, key.frame.height, accuracy: 0.01, "\(key.kind)")
            XCTAssertEqual(frame.minY - 45, key.frame.minY, accuracy: 0.01, "\(key.kind)")
        }

        let landscape = layout(size: CGSize(width: 874, height: 214), compact: true)
        let q = try XCTUnwrap(landscape.key(for: .character("q"))).frame
        let w = try XCTUnwrap(landscape.key(for: .character("w"))).frame
        let p = try XCTUnwrap(landscape.key(for: .character("p"))).frame
        XCTAssertEqual(q.minX, 4, accuracy: 0.01)
        XCTAssertEqual(landscape.size.width - p.maxX, 4, accuracy: 0.01)
        let a = try XCTUnwrap(landscape.key(for: .character("a"))).frame
        XCTAssertEqual(w.minX - q.maxX, 6, accuracy: 0.01)
        XCTAssertEqual(a.minY - q.maxY, 8, accuracy: 0.01)
    }
}
