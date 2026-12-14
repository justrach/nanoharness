import UIKit
import XCTest
@testable import Harness

@MainActor
final class DesktopPolishTests: XCTestCase {
    func testDesktopArtworkShipsAtNativeResolution() {
        let artwork = [
            ("welcome-crane", 672, 448), ("welcome-fox", 672, 448),
            ("welcome-bridge", 672, 448), ("welcome-bell", 672, 448),
            ("welcome-boat", 672, 448), ("welcome-plane", 672, 448),
            ("recovery-connection", 168, 112), ("recovery-key", 144, 144),
            ("recovery-restart", 144, 144),
        ]
        var seen = Set<Data>()
        for (name, width, height) in artwork {
            guard let image = UIImage(named: name), let pixels = image.cgImage,
                  let data = image.pngData() else {
                XCTFail("Missing bundled artwork \(name)")
                continue
            }
            XCTAssertEqual(pixels.width, width, name)
            XCTAssertEqual(pixels.height, height, name)
            XCTAssertFalse([CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(pixels.alphaInfo), name)
            XCTAssertTrue(seen.insert(data).inserted, "\(name) repeats another illustration")
        }
    }

    func testSetupStepsUseTheirOwnDesktopIllustrations() {
        XCTAssertEqual(OnboardingView.Step.allCases.map { $0.artwork.rawValue }, [
            "welcome-crane", "welcome-fox", "welcome-bridge",
            "welcome-bell", "recovery-key", "welcome-boat",
        ])
        XCTAssertEqual(WelcomeArt.plane.rawValue, "welcome-plane")
    }

    func testRecoveryHeadingsPreserveProviderAndPlainErrorMeaning() {
        let closed = "The connection closed before the response finished."
        XCTAssertEqual(ErrorChipView(message: closed).label, "Connection closed")
        XCTAssertEqual(ErrorChipView(message: closed, problem: .signedOut).label, "Signed out")
        XCTAssertEqual(ErrorChipView(message: closed, problem: .limitReached).label, "Limit reached")
        XCTAssertEqual(ErrorChipView(message: closed, allowNotice: false).label, "Error")
        XCTAssertEqual(ErrorChipView(message: closed, allowNotice: false, provider: .chatGPTNew).label,
                       "ChatGPT sign-in required")
        XCTAssertEqual(ErrorChipView(message: "The connection closedown test failed").label, "Error")
        XCTAssertEqual(ErrorChipView(message: "A test said connection closed").label, "Error")
    }

    func testTerminalAfterExitShowsRealStatusAndHidesInput() {
        var info = HostTerminalSessionInfo(id: "term", chatId: "demo", deviceId: "local",
                                           cwd: "/tmp", shell: "sh", exited: false,
                                           exitCode: nil, signal: nil, lastSeq: 0)
        XCTAssertNil(info.exitLabel)
        XCTAssertTrue(info.showsInputControls)
        info.exited = true
        XCTAssertFalse(info.showsInputControls)
        XCTAssertEqual(info.exitLabel, "Exited")
        info.signal = "SIGTERM"
        XCTAssertTrue(info.exitLabel?.contains("SIGTERM") == true)
        XCTAssertEqual(info.exitLabel, "Exited · SIGTERM")
        info.exitCode = 143
        XCTAssertEqual(info.exitLabel, "Exited 143 · SIGTERM")
        info.signal = ""
        XCTAssertEqual(info.exitLabel, "Exited 143")
        info.signal = nil
        info.exitCode = 0
        XCTAssertEqual(info.exitLabel, "Exited 0")
        info.exitCode = 17
        XCTAssertEqual(info.exitLabel, "Exited 17")
    }
}
