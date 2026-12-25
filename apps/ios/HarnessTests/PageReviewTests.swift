import XCTest
@testable import Harness

@MainActor
final class PageReviewTests: XCTestCase {
    private let url = "http://localhost:5173/garden"
    private let viewport = CGSize(width: 1280, height: 800)
    private let image = CGSize(width: 320, height: 200)

    func testPinsStayNormalizedAcrossResizesAndReportCSSPixels() throws {
        var review = PageReview()
        for dimension in [CGFloat.zero, -1, .nan, .infinity] {
            for size in [CGSize(width: dimension, height: 200), CGSize(width: 320, height: dimension)] {
                XCTAssertNil(review.add(at: CGPoint(x: 0, y: 0), in: size))
            }
        }
        let outside: [CGPoint] = [
            .init(x: -1, y: 10), .init(x: 321, y: 10), .init(x: 10, y: -1), .init(x: 10, y: 201),
            .init(x: CGFloat.nan, y: 10), .init(x: 10, y: CGFloat.infinity)
        ]
        for point in outside { XCTAssertNil(review.add(at: point, in: image)) }
        XCTAssertTrue(review.pins.isEmpty)

        let first = try XCTUnwrap(review.add(at: CGPoint(x: 80, y: 150), in: image))
        review.update(id: first, note: "Move Water")
        let smaller = CGSize(width: 160, height: 100)
        let second = try XCTUnwrap(review.add(at: CGPoint(x: 120, y: 25), in: smaller))
        review.update(id: second, note: "Align label")
        XCTAssertEqual(review.pins.map(\.point.x), [0.25, 0.75])
        XCTAssertEqual(review.pins.map(\.point.y), [0.75, 0.25])

        let text = try XCTUnwrap(review.feedback(url: url, viewport: viewport))
        XCTAssertTrue(text.contains("1280") && text.contains("800") && text.contains("CSS"), text)
        // Check each note's marker and coordinates without prescribing punctuation.
        for (note, numbers) in [("Move Water", [first, 320, 600]), ("Align label", [second, 960, 200])] {
            let line = try XCTUnwrap(text.split(separator: "\n").first { $0.contains(note) })
            XCTAssertEqual(line.split { !$0.isNumber }.compactMap { Int($0) }, numbers)
        }
        for dimension in [CGFloat.zero, -1, .nan, .infinity] {
            XCTAssertNil(review.feedback(url: url, viewport: CGSize(width: dimension, height: 800)))
            XCTAssertNil(review.feedback(url: url, viewport: CGSize(width: 1280, height: dimension)))
        }
    }

    func testFeedbackOmitsURLSuffixAndDeletedOrBlankPins() throws {
        var review = PageReview()
        let page = url + "?draft=private#section"
        XCTAssertNil(review.feedback(url: page, viewport: viewport))
        var ids: [Int] = []
        for index in 0..<8 {
            let point = CGPoint(x: index * 40, y: 0)
            ids.append(try XCTUnwrap(review.add(at: point, in: image)))
        }
        XCTAssertEqual(Set(ids).count, 8)
        let full = review.pins
        let corner = CGPoint(x: 320, y: 200)
        XCTAssertNil(review.add(at: corner, in: image))
        XCTAssertEqual(review.pins, full)
        review.update(id: ids[0], note: "Delete this")
        review.remove(id: ids[0])
        review.update(id: ids[1], note: " \t\n")
        XCTAssertNil(review.feedback(url: page, viewport: viewport))

        let added = try XCTUnwrap(review.add(at: corner, in: image))
        XCTAssertFalse(ids.contains(added))
        XCTAssertEqual(review.pins.map(\.id), Array(ids.dropFirst()) + [added])
        XCTAssertEqual(review.pins.last?.point.x, 1)
        XCTAssertEqual(review.pins.last?.point.y, 1)
        review.update(id: added, note: "Old copy")
        review.update(id: added, note: "Increase contrast")
        let text = try XCTUnwrap(review.feedback(url: page, viewport: viewport))
        XCTAssertTrue(text.contains(url))
        for excluded in ["?", "draft", "private", "#section", "Delete this", "Old copy"] {
            XCTAssertFalse(text.contains(excluded), text)
        }
        XCTAssertTrue(text.contains("Increase contrast"))
        for blank in ids.dropFirst() { review.remove(id: blank) }
        XCTAssertEqual(review.feedback(url: page, viewport: viewport), text, "Blank pins must not affect feedback")
        review.remove(id: added)
        XCTAssertNil(review.feedback(url: page, viewport: viewport))
    }
}
