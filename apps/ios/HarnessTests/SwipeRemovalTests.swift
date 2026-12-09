import SwiftUI
import XCTest
@testable import Harness

/// Which swipe actions may take the destructive role (#451, #452, #453).
final class SwipeRemovalTests: XCTestCase {
    private func chat(_ id: String, title: String) -> Chat {
        Chat(id: id, deviceId: "studio", title: title, archived: true, cwd: nil, branch: nil,
             checkoutId: nil, config: nil, lastMessagePreview: nil, lastMessageAt: nil,
             createdAt: 0, spaceId: "site", lastSeenAt: nil)
    }

    private func names(_ chat: Chat) -> HomeFilter.Names {
        HomeFilter.Names(project: "Website", device: "Mac Studio")
    }

    func testOnlyARowThatAlwaysLeavesIsDestructive() {
        XCTAssertEqual(SwipeRemoval.role(for: .leaves), .destructive)
        XCTAssertNil(SwipeRemoval.role(for: .mayStay),
                     "an action that can decline must not let List take its row off screen first")
        XCTAssertNil(SwipeRemoval.role(for: .movesUp),
                     "a row that reappears above must not leave the shelf drawn under it")
    }

    func testHidingRemovesTheRowOnlyWithoutASearch() {
        let draft = chat("a", title: "Draft welcome notes")
        XCTAssertTrue(ArchivedSection.hideRemovesRow(draft, hidden: [], query: "", names: names))
        XCTAssertTrue(ArchivedSection.hideRemovesRow(draft, hidden: [], query: "  ", names: names),
                      "whitespace is no search")
        XCTAssertFalse(ArchivedSection.hideRemovesRow(draft, hidden: [], query: "welcome", names: names),
                       "a search still lists hidden sessions, so Hide leaves the row")
        XCTAssertFalse(ArchivedSection.hideRemovesRow(draft, hidden: ["a"], query: "welcome", names: names),
                       "hiding an already hidden match changes nothing on screen")
    }
}
