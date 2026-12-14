import SwiftUI

/// Only the small polygon layers from the bundled Lottie compositions play.
/// The paper artwork stays at its natural resolution and never moves.
enum ArtMotion {
    static func frame(at elapsed: Double, reduced: Bool) -> Int? {
        guard !reduced, elapsed.isFinite, elapsed >= 0, elapsed < 1.2 else { return nil }
        return Int(elapsed * 30)
    }

    struct Track: Sendable {
        let rgb: Int
        let vertices: [[Double]]
        // [frame, x, y, scale, opacity] in composition coordinates.
        let keys: [[Double]]

        func draw(at frame: Int, in context: inout GraphicsContext) {
            let t = Double(frame)
            guard let next = keys.firstIndex(where: { $0[0] > t }), next > 0 else { return }
            let a = keys[next - 1], b = keys[next]
            let f = (t - a[0]) / (b[0] - a[0])
            func value(_ i: Int) -> Double { a[i] + (b[i] - a[i]) * f }
            let x = value(1), y = value(2), scale = value(3), opacity = value(4)
            guard opacity > 0, scale > 0 else { return }
            var path = Path()
            for (index, vertex) in vertices.enumerated() {
                let point = CGPoint(x: x + vertex[0] * scale, y: y + vertex[1] * scale)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            let ink = Color(red: Double(rgb >> 16) / 255,
                            green: Double((rgb >> 8) & 255) / 255,
                            blue: Double(rgb & 255) / 255, opacity: opacity)
            context.fill(path, with: .color(ink))
        }
    }
}

struct PaperIllustration: View {
    let name: String

    var body: some View {
        Image(decorative: name)
            .resizable()
            .scaledToFit()
            .overlay { PaperAccents(name: name).id(name) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct PaperAccents: View {
    let name: String
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var frame: Int?
    @State private var played = false

    var body: some View {
        Color.clear
            .overlay {
                if let frame, !reduced {
                    Canvas { context, size in
                        let recovery = name.hasPrefix("recovery-")
                        let tracks = recovery ? ArtMotion.recovery :
                            (name == "welcome-plane" ? ArtMotion.flight : ArtMotion.welcome)
                        context.scaleBy(x: size.width / (recovery ? 200 : 300), y: size.height / 200)
                        for track in tracks { track.draw(at: frame, in: &context) }
                    }
                }
            }
            .onDisappear { played = false }
            .task(id: reduced) {
                guard !played else { return }
                played = true
                guard !reduced else { return }
                let start = ContinuousClock.now
                defer { frame = nil }
                while !Task.isCancelled, !reduced {
                    let duration = start.duration(to: .now).components
                    let elapsed = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                    guard let index = ArtMotion.frame(at: elapsed, reduced: reduced) else { return }
                    frame = index
                    do {
                        try await Task.sleep(until: start + .seconds(Double(index + 1) / 30), clock: .continuous)
                    } catch { return }
                }
            }
    }
}
