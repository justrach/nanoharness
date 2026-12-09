// The notices a refused host request leaves on screen (#427, #428, #442),
// drawn from made-up text: each renders with something in it, in Codegraff
// Light and Dark where the surface follows the theme. With
// `REFUSED_OUTCOMES_RENDER_DIR` set in the test runner's environment
// (`TEST_RUNNER_REFUSED_OUTCOMES_RENDER_DIR` through xcodebuild), the
// renders are also saved there as PNGs for a pull request.

import SwiftUI
import XCTest
@testable import Harness

@MainActor
final class RefusedRequestOutcomesRenderTests: XCTestCase {
    private func render<V: View>(_ view: V, name: String, scheme: ColorScheme) throws {
        let renderer = ImageRenderer(content: view
            .frame(width: 390)
            .environment(\.colorScheme, scheme))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage, "\(name) renders")
        XCTAssertGreaterThan(image.size.height, 40, name)
        if let dir = ProcessInfo.processInfo.environment["REFUSED_OUTCOMES_RENDER_DIR"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
            try XCTUnwrap(image.pngData()).write(to: url)
        }
    }

    /// A terminal whose close and resize the host refused, over a made-up shell.
    private struct TerminalNotices: View {
        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Circle().fill(Theme.statusCompleted).frame(width: 7, height: 7)
                    Text("zsh").font(Theme.mono(12, weight: .medium)).foregroundStyle(Theme.text)
                    Text("~/garden-planner").font(Theme.mono(11)).foregroundStyle(Theme.textMuted)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.surface)
                TerminalHostNotice(
                    message: TerminalCloseOutcome.refused("Remote control is off on this computer.")
                        .message(deviceName: "Studio") ?? "",
                    action: "Close again", perform: {})
                TerminalHostNotice(
                    message: terminalResizeMessage("The device didn't respond",
                                                   host: .init(cols: 80, rows: 24), deviceName: "Studio"),
                    action: "Resize again", perform: {})
                VStack(alignment: .leading, spacing: 2) {
                    Text("$ npm run dev")
                    Text("  ready on http://localhost:5173")
                    Text("$ ")
                }
                .font(Theme.mono(12))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .frame(height: 90, alignment: .top)
                .background(Theme.bg)
            }
        }
    }

    func testTerminalNoticesRenderInLightAndDark() throws {
        let store = ThemeStore.shared
        let mode = store.mode
        defer { store.setMode(mode) }
        for (scheme, name) in [(ColorScheme.light, "light"), (.dark, "dark")] {
            store.setMode(scheme == .dark ? .dark : .light)
            try render(TerminalNotices(), name: "terminal-notices-\(name)", scheme: scheme)
        }
    }

    func testSimulatorTypingRefusalRendersOverTheField() throws {
        let view = VStack(alignment: .leading, spacing: 6) {
            SimulatorTypingRefusal(message: SimulatorTyping.failure(
                RelayError.rpc("'é' can't be typed on a US keyboard"), deviceName: "Studio"))
            HStack(spacing: 8) {
                Text("café")
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.12), in: Capsule())
                Image(systemName: "arrow.up.circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
        }
        .padding(12)
        .background(Color.black)
        // The simulator viewer is dark in every theme.
        try render(view, name: "simulator-typing-refusal-dark", scheme: .dark)
    }
}
