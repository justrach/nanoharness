import UIKit
import XCTest

/// The test host's window scene, for tests that mount real windows.
///
/// The host's scene can be missing. A scene still connecting is waited for. A
/// host launched just before SpringBoard crashed on a cold-booted simulator stays
/// running with no scene at all, and asking for one fails on iPhone ("does not
/// support multiple scenes"); `scripts/ios-sim-ready.sh` keeps CI out of that
/// state. Either way, fail the one test with a clear message instead of
/// force-unwrapping and killing the host.
@MainActor
enum TestWindowScene {
    /// The scene a test should mount into: an active one, else one still coming
    /// to the foreground.
    static func preferred<S>(_ scenes: [S], state: (S) -> UIScene.ActivationState) -> S? {
        scenes.first { state($0) == .foregroundActive }
            ?? scenes.first { state($0) == .foregroundInactive }
    }

    /// Polls `scenes` until it offers a foreground scene or `timeout` passes. At the
    /// deadline any scene at all is better than none; `nil` means there was none.
    static func wait<S>(timeout: Duration, poll: Duration = .milliseconds(50),
                        scenes: () -> [S], state: (S) -> UIScene.ActivationState) async -> S? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            let current = scenes()
            if let scene = preferred(current, state: state) { return scene }
            if clock.now >= deadline || Task.isCancelled { return current.first }
            try? await Task.sleep(for: poll)
        }
    }

    /// The host app's window scene, waiting up to `timeout` for it to connect.
    /// Records a failure against the caller and throws if none connects.
    static func connected(timeout: Duration = .seconds(10),
                          file: StaticString = #filePath, line: UInt = #line) async throws -> UIWindowScene {
        let scene = await wait(timeout: timeout,
                               scenes: { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene } },
                               state: \.activationState)
        return try XCTUnwrap(scene, "No window scene connected to the test host within \(timeout); "
                                 + "if SpringBoard restarted after the host launched, "
                                 + "boot the simulator first (scripts/ios-sim-ready.sh)", file: file, line: line)
    }
}
