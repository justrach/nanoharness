import Metal
import SwiftUI

/// A decorative, one-shot illustration. It never reads the microphone or keyboard state.
struct KeyboardIntroductionHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOnscreen = false
    @State private var hasPlayed = false
    @State private var startedAt: Date?

    private static let duration: TimeInterval = 3.2
    private static let shaderName = "codeGraffKeyboardLight"
    private static let hasShader = MTLCreateSystemDefaultDevice()?
        .makeDefaultLibrary()?.makeFunction(name: shaderName) != nil

    private var canPlay: Bool { isOnscreen && scenePhase == .active && !reduceMotion }

    var body: some View {
        GeometryReader { geometry in
            if canPlay, let startedAt {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tick in
                    artwork(width: geometry.size.width, progress: tick.date.timeIntervalSince(startedAt) / Self.duration)
                }
            } else {
                artwork(width: geometry.size.width, progress: 1)
            }
        }
        .frame(height: 88)
        .onGeometryChange(for: Bool.self) { geometry in
            // List can prepare its rows before they enter the viewport; don't use onAppear alone.
            guard let viewport = geometry.bounds(of: .scrollView) else { return true }
            let visible = CGRect(origin: .zero, size: geometry.size).intersection(viewport)
            return !visible.isNull && visible.height >= geometry.size.height * 0.5 && visible.width > 0
        } action: { isOnscreen = $0 }
        .onDisappear { startedAt = nil }
        .task(id: canPlay) {
            guard canPlay, !hasPlayed, !Task.isCancelled else { return }
            hasPlayed = true
            startedAt = .now
            // SwiftUI cancels the timer when we leave the viewport, background the app, or
            // enable Reduce Motion. The finite timeline is removed rather than left ticking.
            defer { startedAt = nil }
            try? await Task.sleep(for: .seconds(Self.duration))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func artwork(width: CGFloat, progress: Double) -> some View {
        KeyboardGestureArtwork(progress: progress, shaderAvailable: Self.hasShader)
            .frame(width: 300, height: 88)
            .scaleEffect(min(1, width / 300))
            .frame(width: width, height: 88)
    }
}

/// The swipe travels over the key centers, then continues as a single spoken beat.
struct KeyboardGestureArtwork: View {
    let progress: Double
    let shaderAvailable: Bool

    private static let amplitudes: [CGFloat] = [3, 6, 12, 8, 17, 29, 39, 24, 13, 8, 16, 25, 19, 10, 6, 3]

    private func phase(_ start: Double, _ end: Double) -> Double {
        let t = min(1, max(0, (progress - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    var body: some View {
        let ripple = phase(0.62, 0.98)
        let press = sin(.pi * phase(0.62, 0.84))
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                drawKeyboard(in: context)
                drawVoice(in: context)
            }
            if ripple > 0, ripple < 1, shaderAvailable {
                Theme.accent
                    .frame(width: 60, height: 60)
                    .colorEffect(ShaderLibrary.codeGraffKeyboardLight(.float(Float(ripple))))
                    .position(x: 270, y: 44)
            }
            Image(systemName: "mic.fill")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(Theme.accent)
                .frame(width: 36, height: 36)
                .background(Theme.accent.opacity(0.11 + 0.12 * press), in: Circle())
                .scaleEffect(1 - 0.08 * press)
                .position(x: 270, y: 44)
        }
    }

    private func drawKeyboard(in context: GraphicsContext) {
        let plate = Path(roundedRect: CGRect(x: 1, y: 9, width: 154, height: 70), cornerRadius: 12)
        context.fill(plate, with: .color(Theme.surface))
        context.stroke(plate, with: .color(Theme.border), lineWidth: 1)

        var swipe = Path()
        swipe.move(to: CGPoint(x: 28, y: 36))
        swipe.addCurve(to: CGPoint(x: 70, y: 22), control1: CGPoint(x: 47, y: 36), control2: CGPoint(x: 52, y: 22))
        swipe.addCurve(to: CGPoint(x: 112, y: 50), control1: CGPoint(x: 90, y: 22), control2: CGPoint(x: 90, y: 50))
        swipe.addQuadCurve(to: CGPoint(x: 141, y: 36), control: CGPoint(x: 129, y: 50))
        let stroke = swipe.trimmedPath(from: 0, to: phase(0, 0.48))
        let tip = stroke.currentPoint ?? CGPoint(x: 28, y: 36)
        let pressure = phase(0, 0.08) * (1 - phase(0.46, 0.56))

        func key(_ x: CGFloat, _ y: CGFloat, width: CGFloat = 11) {
            let distance = hypot(x - tip.x, y - tip.y)
            let depth = max(0, 1 - distance / 13) * pressure
            let rect = CGRect(x: x - width / 2, y: y - 5.5, width: width, height: 11)
            let face = Path(roundedRect: rect.offsetBy(dx: 0, dy: depth * 1.5), cornerRadius: 3)
            context.fill(Path(roundedRect: rect.offsetBy(dx: 0, dy: 1.5), cornerRadius: 3), with: .color(Theme.text.opacity(0.18)))
            context.fill(face, with: .color(Theme.surfaceRaised))
            context.fill(face, with: .color(Theme.accent.opacity(depth * 0.45)))
            context.stroke(face, with: .color(Theme.text.opacity(0.16)), lineWidth: 0.65)
        }
        for row in 0..<3 {
            for column in 0..<(10 - row) {
                key(15 + CGFloat(row * 7 + column * 14), 22 + CGFloat(row * 14))
            }
        }
        key(22, 64, width: 25)
        key(78, 64, width: 81)
        key(134, 64, width: 25)
        context.stroke(stroke, with: .color(Theme.accent.opacity(0.72 + pressure * 0.28)),
                       style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
        let radius = 2.8 + pressure * 1.5
        context.fill(Path(ellipseIn: CGRect(x: tip.x - radius, y: tip.y - radius, width: 2 * radius, height: 2 * radius)),
                     with: .color(Theme.accent))
    }

    private func drawVoice(in context: GraphicsContext) {
        for (index, height) in Self.amplitudes.enumerated() {
            let delay = 0.38 + Double(index) * 0.018
            let beat = sin(.pi * phase(delay, delay + 0.3))
            let h = 3 + (height - 3) * (phase(delay, delay + 0.15) + 0.35 * beat)
            let rect = CGRect(x: 166 + CGFloat(index) * 5, y: 44 - h / 2, width: 3, height: h)
            context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                         with: .color(Theme.accent.opacity(0.72 + 0.28 * beat)))
        }
    }
}
