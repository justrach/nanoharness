// A simulator on your Mac, live: its screen streams in over the relay and
// your touches, typing, and hardware buttons go back to it. Opened from
// Settings > Simulators.

import SwiftUI
import UIKit

struct SimulatorScreenView: View {
    let deviceId: String
    let simulator: SimulatorDevice

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var status: String? = "Connecting…"
    @State private var typing = false
    @State private var draft = ""
    @State private var input = InputQueue()
    @State private var typedText = SimulatorTyping()
    @State private var shuttingDown = false
    @State private var shutdownError: String?
    @FocusState private var draftFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            header
            screen
            if typing { keyboardBar }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { await watch() }
        .onAppear {
            input.send = { [deviceId, simulator, model] event in
                try await model.simulatorHost().simulatorInput(deviceId: deviceId,
                                                               simulatorId: simulator.id,
                                                               input: event)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            circleButton("xmark", label: "Close") { dismiss() }
                .accessibilityIdentifier("simulator-close")
            Spacer()
            Text(simulator.name)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer()
            Menu {
                Button {
                    typing.toggle()
                    draftFocused = typing
                } label: {
                    Label(typing ? "Hide keyboard" : "Type", systemImage: "keyboard")
                }
                Button { input.enqueue(.button(.lock)) } label: {
                    Label("Lock", systemImage: "lock")
                }
                Button { input.enqueue(.button(.volumeUp)) } label: {
                    Label("Volume up", systemImage: "speaker.plus")
                }
                Button { input.enqueue(.button(.volumeDown)) } label: {
                    Label("Volume down", systemImage: "speaker.minus")
                }
                Divider()
                Button(role: .destructive) {
                    Task { await shutDown() }
                } label: {
                    Label(shuttingDown ? "Shutting down…" : "Shut down", systemImage: "power")
                }
                .disabled(shuttingDown)
            } label: {
                circleLabel("ellipsis")
            }
            .accessibilityLabel("More")
            .accessibilityIdentifier("simulator-more")
            circleButton("house", label: "Home") { input.enqueue(.button(.home)) }
                .accessibilityIdentifier("simulator-home")
        }
        .padding(.top, 4)
        .alert("Couldn't shut down \(simulator.name)", isPresented: Binding(
            get: { shutdownError != nil },
            set: { if !$0 { shutdownError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shutdownError ?? "")
        }
    }

    /// Leave only once the Mac says the simulator stopped (#440).
    private func shutDown() async {
        guard !shuttingDown else { return }
        shuttingDown = true
        defer { shuttingDown = false }
        var failure: Error?
        do {
            try await model.simulatorHost().shutdownSimulator(deviceId: deviceId, simulatorId: simulator.id)
        } catch {
            failure = error
        }
        switch SimulatorShutdownOutcome(error: failure, deviceName: model.deviceName(deviceId)) {
        case .stopped:
            dismiss()
        case .stillRunning(let reason):
            shutdownError = reason
        }
    }

    private var screen: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .overlay { touchSurface }
                    .accessibilityLabel("\(simulator.name) screen")
                    .accessibilityIdentifier("simulator-screen")
            }
            if let status {
                VStack(spacing: 10) {
                    if image == nil { ProgressView().tint(.white) }
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Sits exactly over the fitted image, so a touch's fraction of this view
    /// is its fraction of the simulator's screen.
    private var touchSurface: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            let point = fraction(value.location, in: geo.size)
                            let began = value.translation == .zero && !input.touching
                            input.touching = true
                            input.enqueue(.touch(began ? .begin : .move, x: point.x, y: point.y))
                        }
                        .onEnded { value in
                            let point = fraction(value.location, in: geo.size)
                            input.touching = false
                            input.enqueue(.touch(.end, x: point.x, y: point.y))
                        }
                )
        }
    }

    private var keyboardBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let refusal = typedText.refusal {
                SimulatorTypingRefusal(message: refusal)
            }
            HStack(spacing: 8) {
                TextField("Type on the simulator", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($draftFocused)
                    .accessibilityIdentifier("simulator-type-field")
                    .submitLabel(.send)
                    .onSubmit {
                        submit(enter: true)
                        draftFocused = true
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.12), in: Capsule())
                    .foregroundStyle(.white)
                circleButton("delete.left", label: "Delete") { input.enqueue(.key("backspace")) }
                circleButton("arrow.up.circle", label: "Send") { submit(enter: false) }
                    .disabled(typedText.sending != nil)
            }
        }
    }

    /// Send the field's text (and Enter, for Return). The field clears only
    /// once the Mac took the text, and Enter follows only text it took (#442).
    private func submit(enter: Bool) {
        guard let step = typedText.submit(draft, enter: enter) else { return }
        send(step)
    }

    private func send(_ step: SimulatorTyping.Step) {
        let event: SimulatorInput = switch step {
        case .text(let text): .text(text)
        case .enter: .key("enter")
        }
        input.enqueue(event) { error in
            let deviceName = model.deviceName(deviceId)
            if let error {
                typedText.refused(step, reason: SimulatorTyping.failure(error, deviceName: deviceName))
                return
            }
            let next = typedText.accepted(step, draft: draft)
            draft = next.draft
            if let following = next.send { send(following) }
        }
    }

    private func circleButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { circleLabel(symbol) }
            .accessibilityLabel(label)
    }

    private func circleLabel(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(Color.white.opacity(0.14), in: Circle())
    }

    private func fraction(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(x: min(max(point.x / size.width, 0), 1),
                       y: min(max(point.y / size.height, 0), 1))
    }

    /// Stream frames until the view goes away, reconnecting through gaps. Each
    /// connection asks for the current network's frame rate (fewer on cellular).
    private func watch() async {
        var retry: UInt64 = 500_000_000
        while !Task.isCancelled {
            do {
                let fps = await SimulatorStreamRate.current()
                let stream = try await model.simulatorHost().simulatorScreen(deviceId: deviceId,
                                                                             simulatorId: simulator.id,
                                                                             maxFps: fps)
                for try await frame in stream {
                    guard !Task.isCancelled else { return }
                    let decoded = await Task.detached(priority: .userInitiated) {
                        Data(base64Encoded: frame.jpeg).flatMap(UIImage.init(data:))
                    }.value
                    if let decoded {
                        image = decoded
                        status = nil
                        retry = 500_000_000
                    }
                }
                status = "Reconnecting…"
            } catch {
                guard !Task.isCancelled else { return }
                if case RelayError.rpc(let message) = error {
                    status = message.contains("unknown method")
                        ? "Update CodeGraff on \(model.deviceName(deviceId)) to view its simulators."
                        : message
                } else {
                    status = "Reconnecting…"
                }
            }
            try? await Task.sleep(nanoseconds: retry)
            retry = min(retry * 2, 5_000_000_000)
        }
    }
}

/// Sends input in order, one call at a time, without holding up the gesture.
/// Moves coalesce: a move still waiting is replaced by the newer one. An
/// event queued with `done` hears whether the Mac took it.
@MainActor
final class InputQueue {
    var send: ((SimulatorInput) async throws -> Void)?
    var touching = false
    private var pending: [(event: SimulatorInput, done: ((Error?) -> Void)?)] = []
    private var draining = false

    func enqueue(_ event: SimulatorInput, done: ((Error?) -> Void)? = nil) {
        if done == nil, case .touch(.move, _, _) = event,
           let last = pending.last, last.done == nil, case .touch(.move, _, _) = last.event {
            pending[pending.count - 1].event = event
        } else {
            pending.append((event, done))
        }
        guard !draining else { return }
        draining = true
        Task { await drain() }
    }

    private func drain() async {
        while !pending.isEmpty {
            let (event, done) = pending.removeFirst()
            do {
                guard let send else { throw RelayError.notConnected }
                try await send(event)
                done?(nil)
            } catch {
                done?(error)
            }
        }
        draining = false
    }
}

/// How a shutdown the viewer asked for ended: only a Mac that says it stopped
/// closes the viewer (#440).
enum SimulatorShutdownOutcome: Equatable {
    case stopped
    case stillRunning(String)

    init(error: Error?, deviceName: String) {
        guard let error else {
            self = .stopped
            return
        }
        self = .stillRunning(SimulatorHosts.failure(error, deviceName: deviceName))
    }
}

/// The viewer's typing field against the Mac (#442): text waits in the field
/// until the Mac takes it, and Return's Enter goes only after text it took.
struct SimulatorTyping: Equatable {
    enum Step: Equatable {
        case text(String)
        case enter
    }

    /// The text sent and not yet answered.
    private(set) var sending: String?
    /// Return was pressed with that text: Enter follows once it is taken.
    private(set) var enterAfter = false
    /// Why the last text or Enter didn't reach the simulator.
    private(set) var refusal: String?

    /// Send (`enter` false) or Return (`enter` true) with `draft` in the field.
    /// Returns what to send now; nothing while an earlier text is unanswered.
    mutating func submit(_ draft: String, enter: Bool) -> Step? {
        guard sending == nil else { return nil }
        refusal = nil
        guard !draft.isEmpty else { return enter ? .enter : nil }
        sending = draft
        enterAfter = enter
        return .text(draft)
    }

    /// The Mac took `step`. Returns the field's text now (what was sent comes
    /// off the front; anything typed since stays) and what to send next.
    mutating func accepted(_ step: Step, draft: String) -> (draft: String, send: Step?) {
        guard case .text(let sent) = step, sending == sent else { return (draft, nil) }
        sending = nil
        let next: Step? = enterAfter ? .enter : nil
        enterAfter = false
        let remaining = draft.hasPrefix(sent) ? String(draft.dropFirst(sent.count)) : draft
        return (remaining, next)
    }

    /// The Mac refused `step`, or never got it: the text stays in the field
    /// and no Enter follows.
    mutating func refused(_ step: Step, reason: String) {
        if case .text(let sent) = step, sending == sent {
            sending = nil
            enterAfter = false
        }
        refusal = reason
    }

    /// How a refused text or key reads.
    static func failure(_ error: Error, deviceName: String) -> String {
        "Not typed: \(SimulatorHosts.failure(error, deviceName: deviceName))"
    }
}

/// Why the last text didn't reach the simulator, above the typing field.
struct SimulatorTypingRefusal: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("simulator-type-refusal")
    }
}
