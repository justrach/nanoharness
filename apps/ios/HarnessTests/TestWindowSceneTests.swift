import UIKit
import XCTest

/// The wait behind `TestWindowScene.connected`, driven with stand-in scenes so a
/// late or missing scene can be shown without a slow simulator.
@MainActor
final class TestWindowSceneTests: XCTestCase {
    private struct Scene: Equatable {
        let name: String
        let state: UIScene.ActivationState
    }

    func testPrefersAnActiveSceneThenOneComingToTheForeground() {
        let background = Scene(name: "background", state: .background)
        let inactive = Scene(name: "inactive", state: .foregroundInactive)
        let active = Scene(name: "active", state: .foregroundActive)
        XCTAssertEqual(TestWindowScene.preferred([background, inactive, active], state: \.state), active)
        XCTAssertEqual(TestWindowScene.preferred([background, inactive], state: \.state), inactive)
        XCTAssertNil(TestWindowScene.preferred([background], state: \.state))
        XCTAssertNil(TestWindowScene.preferred([Scene](), state: \.state))
    }

    /// The first test can start before the host connects its scene. The wait must
    /// see the scene that arrives a few polls later rather than give up at once.
    func testWaitsForASceneThatConnectsLate() async {
        var polls = 0
        let late = Scene(name: "late", state: .foregroundActive)
        let found = await TestWindowScene.wait(timeout: .seconds(5), poll: .milliseconds(10), scenes: { () -> [Scene] in
            polls += 1
            return polls < 4 ? [] : [late]
        }, state: \.state)
        XCTAssertEqual(found, late)
        XCTAssertEqual(polls, 4)
    }

    func testWaitsForABackgroundSceneToComeForward() async {
        var polls = 0
        let found = await TestWindowScene.wait(timeout: .seconds(5), poll: .milliseconds(10), scenes: { () -> [Scene] in
            polls += 1
            return [Scene(name: "host", state: polls < 3 ? .background : .foregroundActive)]
        }, state: \.state)
        XCTAssertEqual(found, Scene(name: "host", state: .foregroundActive))
    }

    /// No scene at all ends the wait at the deadline with nothing, which
    /// `connected` turns into one failed test instead of a crashed host.
    func testNoSceneEndsAtTheDeadlineWithNothing() async {
        let clock = ContinuousClock()
        let start = clock.now
        let found = await TestWindowScene.wait(timeout: .milliseconds(200), poll: .milliseconds(20),
                                               scenes: { [Scene]() }, state: \.state)
        XCTAssertNil(found)
        XCTAssertGreaterThanOrEqual(clock.now - start, .milliseconds(200))
    }

    func testABackgroundSceneIsStillUsedAtTheDeadline() async {
        let background = Scene(name: "background", state: .background)
        let found = await TestWindowScene.wait(timeout: .milliseconds(100), poll: .milliseconds(20),
                                               scenes: { [background] }, state: \.state)
        XCTAssertEqual(found, background)
    }

    func testTheTestHostHasAWindowScene() async throws {
        let scene = try await TestWindowScene.connected()
        XCTAssertTrue(UIApplication.shared.connectedScenes.contains(scene))
    }
}
