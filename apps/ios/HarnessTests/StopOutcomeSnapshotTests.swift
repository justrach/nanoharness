import Loro
import SwiftUI
import XCTest
@testable import Harness

@MainActor
final class StopOutcomeSnapshotTests: XCTestCase {
    /// Render the session itself, with the host's refusal already in the ledger
    /// and no active run. Set TEST_RUNNER_STOP_OUTCOME_SNAP_DIR for the PNGs.
    func testCaptureRejectedStopIfRequested() async throws {
        guard let dir = ProcessInfo.processInfo.environment["STOP_OUTCOME_SNAP_DIR"] else { return }
        let scene = try await TestWindowScene.connected()
        let chat = Chat(id: "stop-snapshot", deviceId: "host", title: "Release notes", archived: false,
                        cwd: "/synthetic", branch: nil, checkoutId: nil, config: nil, lastMessagePreview: nil,
                        lastMessageAt: nil, createdAt: 1, spaceId: nil, lastSeenAt: nil)
        let model = AppModel()
        model.demo = DemoDataset(devices: [], spaces: [], chats: [chat], sessions: [:])
        let store = try XCTUnwrap(model.sessionStore(for: chat))
        store.sendInterrupt()
        let row = try XCTUnwrap(store.doc.getList(id: "commands").get(index: 0)?.asLoroMap())
        try row.insert(key: "status", v: "rejected")
        store.doc.commit()
        store.project()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while store.docIsBusy, clock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.docIsBusy)
        store.setEntries([MessageEntry(id: "prompt", role: .user, parts: [.text(id: "text", text: "Draft the release notes.")], createdAt: 1, deviceId: "phone")])

        let theme = ThemeStore.shared
        let previous = theme.mode
        defer { theme.setMode(previous) }
        let directory = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for mode in [ThemeStore.Mode.light, .dark] {
            theme.setMode(mode)
            let window = UIWindow(windowScene: scene)
            window.frame = scene.screen.bounds
            window.overrideUserInterfaceStyle = mode == .light ? .light : .dark
            window.rootViewController = UIHostingController(rootView: NavigationStack { SessionView(chatId: chat.id) }
                .environment(model).environment(\.colorScheme, theme.colorScheme))
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try XCTUnwrap(image.pngData()).write(to: directory.appendingPathComponent("stop-\(mode == .light ? "light" : "dark").png"))
        }
    }
}
