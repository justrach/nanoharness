import XCTest
@testable import Harness

final class CoverSessionDrawerTests: XCTestCase {
    func testDrawerSlidesWithin150MillisecondsUnlessMotionIsReduced() throws {
        let duration = try XCTUnwrap(CoverSessionDrawer.slideDuration(reduceMotion: false))
        XCTAssertGreaterThan(duration, 0)
        XCTAssertLessThanOrEqual(duration, 0.15)
        XCTAssertNil(CoverSessionDrawer.slideDuration(reduceMotion: true))
    }

    func testDrawerSearchPreservesRecentFirstOrder() {
        let older = Chat(id: "a", deviceId: "demo", title: "Build app", archived: false, createdAt: 1)
        let newer = Chat(id: "b", deviceId: "demo", title: "Rebuild index", archived: false, createdAt: 2)
        let newest = Chat(id: "c", deviceId: "demo", title: "Fix search", archived: false, createdAt: 3)
        let overview = [older, newest, newer]
        XCTAssertEqual(CoverSessionDrawer.sessions(overview, query: " "), [newest, newer, older])
        XCTAssertEqual(CoverSessionDrawer.sessions(overview, query: " BUILD "), [newer, older])
        XCTAssertTrue(CoverSessionDrawer.sessions(overview, query: "nothing").isEmpty)
    }

    func testDrawerSearchTrimsNewlines() {
        let chat = Chat(id: "a", deviceId: "demo", title: "Build تطبيق", archived: false, createdAt: 1)
        XCTAssertEqual(CoverSessionDrawer.sessions([chat], query: "\r\nتطبيق\n"), [chat])
    }

    func testSelectiveDrawerSearchCost() {
        // Shuffle recency deterministically. Only ten titles match the search.
        let chats = (0..<1_000).map { (i: Int) -> Chat in
            let created = Int64((i * 317) % 1_000)
            let title = i % 100 == 0 ? "Build" : "Review"
            return Chat(id: String(i), deviceId: "demo", title: title, archived: false, createdAt: created)
        }
        func baseline() -> [Chat] {
            sortActive(chats).filter { $0.displayTitle.localizedCaseInsensitiveContains("build") }
        }
        let expected = baseline().map(\.id)
        XCTAssertEqual(expected.count, 10)
        func elapsed(_ search: () -> [Chat]) -> Double {
            let start = CFAbsoluteTimeGetCurrent()
            let result = search()
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
            XCTAssertEqual(result.map(\.id), expected)
            return ms
        }
        var before: [Double] = [], after: [Double] = []
        for _ in 0..<21 {
            before.append(elapsed(baseline))
            after.append(elapsed { CoverSessionDrawer.sessions(chats, query: "build") })
        }
        let original = before.sorted()[10], current = after.sorted()[10]
        print("PERF drawer search 1000 chats, baseline \(original) ms, current \(current) ms")
        XCTAssertLessThan(current * 1.5, original)
    }

    func testOnlyTheDuoCoverOffersTheDrawer() {
        XCTAssertTrue(CoverSessionDrawer.isAvailable(duo: true, compactWidth: true, fold: .none))
        XCTAssertFalse(CoverSessionDrawer.isAvailable(duo: false, compactWidth: true, fold: .none))
        XCTAssertFalse(CoverSessionDrawer.isAvailable(duo: true, compactWidth: false, fold: .none))
        XCTAssertFalse(CoverSessionDrawer.isAvailable(duo: true, compactWidth: true,
                                                     fold: .sideBySide(leading: 300, gap: 20)))
        XCTAssertFalse(CoverSessionDrawer.isAvailable(duo: true, compactWidth: true,
                                                     fold: .stacked(top: 300, gap: 20)))
    }

    func testWholeNavigationPageMovesWithoutShrinkingTheChat() {
        // The drawer includes its own 84pt native rail. Translate the full old
        // page so Back (at x 418) lands in the 64pt strip at x 16.
        let width: CGFloat = 466
        let drawer = CoverSessionDrawer.width(in: width)
        XCTAssertEqual(drawer, 402)
        XCTAssertEqual(width - drawer, 64)
        XCTAssertEqual(drawer - 84, 318)
        XCTAssertEqual(CoverSessionDrawer.chatOffset(shown: false, width: width), 0)
        XCTAssertEqual(CoverSessionDrawer.chatOffset(shown: true, width: width), -drawer)
        XCTAssertEqual(418 + CoverSessionDrawer.chatOffset(shown: true, width: width), 16)
        XCTAssertEqual(CoverSessionDrawer.width(in: 200), 164)
        XCTAssertEqual(CoverSessionDrawer.width(in: 0), 0)
    }
}
