import Foundation
import XCTest
@testable import Harness

final class KeyboardNudgeKindTests: XCTestCase {
    func testNewcomerSeesIntroduction() {
        XCTAssertEqual(kind(), .introduction)
        XCTAssertEqual(kind(microphoneAllowed: true), .introduction,
                       "App microphone permission alone is not keyboard use")
    }

    func testEnabledKeyboardWithMissingPermissionsResumesSetup() {
        XCTAssertEqual(kind(enabled: true), .resumeSetup)
        XCTAssertEqual(kind(enabled: true, microphoneAllowed: true), .resumeSetup)
        XCTAssertEqual(kind(enabled: true, fullAccess: true), .resumeSetup)
    }

    func testPreviouslyUsedButDisabledKeyboardResumesSetup() {
        XCTAssertEqual(kind(lastSeenAt: 1), .resumeSetup)
        XCTAssertEqual(kind(fullAccess: true, microphoneAllowed: true, lastSeenAt: 1), .resumeSetup)
    }

    func testDemoAndDismissalHideBothCardKinds() {
        XCTAssertEqual(kind(isDemo: true), .hidden)
        XCTAssertEqual(kind(isDemo: true, enabled: true), .hidden)
        XCTAssertEqual(kind(dismissed: true), .hidden)
        XCTAssertEqual(kind(dismissed: true, lastSeenAt: 1), .hidden)
    }

    func testFullyConfiguredKeyboardHidesNudgeEvenWithoutUsageHistory() {
        XCTAssertEqual(kind(enabled: true, fullAccess: true, microphoneAllowed: true), .hidden)
        XCTAssertEqual(kind(enabled: true, fullAccess: true, microphoneAllowed: true, lastSeenAt: 1), .hidden)
    }

    private func kind(
        isDemo: Bool = false,
        dismissed: Bool = false,
        enabled: Bool = false,
        fullAccess: Bool = false,
        microphoneAllowed: Bool = false,
        lastSeenAt: TimeInterval = 0
    ) -> KeyboardNudgeKind {
        KeyboardNudgeKind.resolve(
            isDemo: isDemo,
            dismissed: dismissed,
            isKeyboardEnabled: enabled,
            hasObservedFullAccess: fullAccess,
            isMicrophoneAllowed: microphoneAllowed,
            lastSeenAt: lastSeenAt
        )
    }
}
