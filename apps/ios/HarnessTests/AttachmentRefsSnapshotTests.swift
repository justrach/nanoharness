// Renders the transcript's user bubbles for prompts that carry files (#436),
// from synthetic prompts only, in the Codegraff Light and Dark appearances.
// Runs only when ATTACHMENT_REFS_SNAP_DIR names a folder for the PNGs
// (`TEST_RUNNER_ATTACHMENT_REFS_SNAP_DIR=… xcodebuild test …`).

import SwiftUI
import XCTest
@testable import Harness

@MainActor
final class AttachmentRefsSnapshotTests: XCTestCase {
    private static let device = "synthetic-mac"

    /// What the phone writes: files, then images.
    private static let phonePrompt = """
    Compare the spec with the mockup

    Attached files (local files — open them to view):
    - /synthetic/uploads/spec draft.md
    - /synthetic/uploads/metrics.csv

    Attached images (local files — open them to view):
    - /synthetic/uploads/mockup.png
    """

    /// What older desktop builds wrote: a text file under the image header.
    private static let legacyDesktopPrompt = """
    Read the report

    Attached images (local files — open them to view):
    - /synthetic/uploads/report.txt
    """

    private static func mockupPNG() -> Data {
        let size = CGSize(width: 224, height: 160)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.86, green: 0.89, blue: 0.95, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.35, green: 0.45, blue: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(x: 16, y: 16, width: 192, height: 24))
            UIColor(white: 1, alpha: 1).setFill()
            ctx.fill(CGRect(x: 16, y: 52, width: 88, height: 92))
            ctx.fill(CGRect(x: 120, y: 52, width: 88, height: 92))
        }
        return image.pngData() ?? Data()
    }

    func testSnapshotFileAttachmentBubblesIfRequested() throws {
        guard let dir = ProcessInfo.processInfo.environment["ATTACHMENT_REFS_SNAP_DIR"], !dir.isEmpty else {
            return
        }
        AttachmentImageCache.shared.seed(deviceId: Self.device, path: "/synthetic/uploads/mockup.png",
                                         name: "mockup.png", data: Self.mockupPNG())
        let store = ThemeStore.shared
        let previous = store.mode
        defer { store.setMode(previous) }
        let dirURL = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        for (mode, style, name) in [(ThemeStore.Mode.light, UIUserInterfaceStyle.light, "light"),
                                    (.dark, .dark, "dark")] {
            store.setMode(mode)
            let view = VStack(alignment: .trailing, spacing: 20) {
                // Expanded, so every line the bubble would show is in the picture.
                UserBubble(text: Self.phonePrompt, deviceId: Self.device, expanded: true)
                UserBubble(text: Self.legacyDesktopPrompt, deviceId: Self.device, expanded: true)
            }
            .padding(16)
            .frame(width: 390, alignment: .trailing)
            .background(Theme.bg)
            .environment(\.colorScheme, store.colorScheme)
            let controller = UIHostingController(rootView: view)
            controller.overrideUserInterfaceStyle = style
            controller.safeAreaRegions = []
            let size = controller.sizeThatFits(in: CGSize(width: 390, height: 2000))
            controller.view.frame = CGRect(origin: .zero, size: CGSize(width: 390, height: ceil(size.height)))
            controller.view.backgroundColor = UIColor(Theme.bg)
            controller.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
                controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
            }
            try XCTUnwrap(image.pngData()).write(to: dirURL.appendingPathComponent("ios-attachments-\(name).png"))
        }
    }
}
