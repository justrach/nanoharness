// Inline voice dictation UI (Hex / Claude Code style): compact waveform bar
// directly above the composer pill and hold/tap/slide-to-cancel mic button.

import SwiftUI
import UIKit

struct InlineWaveformView: View {
    let levels: [Double]
    var tint: Color = Theme.accent

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                let norm = min(max(level, 0), 1)
                Capsule(style: .continuous)
                    .fill(norm > 0.08 ? tint : Theme.textMuted.opacity(0.45))
                    .frame(width: 2.5, height: 4 + norm * 14)
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.08), value: levels)
        .accessibilityHidden(true)
    }
}

struct InlineDictationBanner: View {
    let controller: InlineDictationController
    var onOpenHandsFreeVoice: (() -> Void)? = nil

    @State private var pulse = false

    var body: some View {
        if controller.showsOverlay {
            Group {
                switch controller.phase {
                case .starting:
                    startingPill
                case .recording(let mode, let elapsedSec, _):
                    recordingPill(mode: mode, elapsedSec: elapsedSec)
                case .transcribing:
                    transcribingPill
                case .needsDownload(let hostId, let hostName, let totalBytes):
                    needsDownloadCard(hostId: hostId, hostName: hostName, totalBytes: totalBytes)
                case .downloading(_, let hostName, let partBytes, let totalBytes):
                    downloadingCard(hostName: hostName, partBytes: partBytes, totalBytes: totalBytes)
                case .error(let message):
                    errorCard(message: message)
                case .idle:
                    if let notice = controller.notice, !notice.isEmpty {
                        noticePill(notice)
                    }
                }
            }
            .padding(.horizontal, 16)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private var startingPill: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Starting mic…")
                .font(Theme.sans(12.5, weight: .medium))
                .foregroundStyle(Theme.textMuted)
            Spacer(minLength: 8)
            cancelCircleButton(identifier: "dictation-cancel")
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .glassEffect(.regular.interactive(), in: Capsule())
        .accessibilityIdentifier("dictation-banner-starting")
    }

    private func recordingPill(mode: InlineDictationRules.Mode, elapsedSec: Int) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(controller.slidingToCancel ? Theme.textMuted : Theme.danger)
                .frame(width: 8, height: 8)
                .scaleEffect(pulse ? 1.18 : 0.88)
                .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }
                .onDisappear { pulse = false }

            InlineWaveformView(
                levels: controller.audioLevels,
                tint: controller.slidingToCancel ? Theme.danger : Theme.accent
            )

            Text(InlineDictationRules.formatElapsed(elapsedSec))
                .font(Theme.sans(12, weight: .medium))
                .foregroundStyle(Theme.textMuted)
                .monospacedDigit()

            Spacer(minLength: 4)

            if mode == .hold {
                Text(controller.slidingToCancel ? "Release to cancel" : "Release · ⇠ cancel")
                    .font(Theme.sans(11.5, weight: .medium))
                    .foregroundStyle(controller.slidingToCancel ? Theme.danger : Theme.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                providerMenuPill
                cancelCircleButton(identifier: "dictation-cancel")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .glassEffect(.regular.interactive(), in: Capsule())
        .accessibilityIdentifier("dictation-banner-recording")
    }

    private var transcribingPill: some View {
        let label: String = {
            if controller.provider.isDesktopHost, let host = controller.activeHostName, !host.isEmpty {
                return "Transcribing on \(host)…"
            }
            if let summary = controller.activeBackendSummary, !summary.isEmpty {
                return "Finalizing · \(summary)…"
            }
            return "Transcribing…"
        }()

        return HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(label)
                .font(Theme.sans(12.5, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            cancelCircleButton(identifier: "dictation-cancel")
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .glassEffect(.regular.interactive(), in: Capsule())
        .accessibilityIdentifier("dictation-banner-transcribing")
    }

    private func needsDownloadCard(hostId: String, hostName: String, totalBytes: UInt64) -> some View {
        let sizeLabel = VoiceTranscriptionRules.formatBytes(totalBytes)
        let target = hostId == SessionVoiceManager.localDeviceHostId ? "this device" : hostName
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(controller.provider.shortName) model needed on \(target) (\(sizeLabel))")
                    .font(Theme.sans(12.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                Spacer(minLength: 4)
                cancelCircleButton(identifier: "dictation-dismiss")
            }
            HStack(spacing: 8) {
                Button {
                    Task { await controller.downloadModel() }
                } label: {
                    Text("Download (\(sizeLabel))")
                        .font(Theme.sans(12.5, weight: .semibold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(controller.isStartingDownload)
                .accessibilityIdentifier("dictation-download")

                providerMenuPill
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 0.5)
        )
        .accessibilityIdentifier("dictation-banner-download")
    }

    private func downloadingCard(hostName: String, partBytes: UInt64, totalBytes: UInt64) -> some View {
        let total = max(totalBytes, 1)
        let progress = VoiceTranscriptionRules.formatProgress(partBytes: partBytes, totalBytes: total)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Downloading \(controller.provider.shortName) (\(progress))…")
                    .font(Theme.sans(12, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Cancel") {
                    Task { await controller.cancelDownload() }
                }
                .font(Theme.sans(12, weight: .semibold))
                .foregroundStyle(Theme.danger)
                .accessibilityIdentifier("dictation-cancel-download")
            }
            ProgressView(value: Double(partBytes), total: Double(total))
                .tint(Theme.accent)
            if !hostName.isEmpty && !controller.provider.isOnDeviceLocal {
                Text("Downloading onto \(hostName)")
                    .font(Theme.sans(11))
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 0.5)
        )
        .accessibilityIdentifier("dictation-banner-downloading")
    }

    private func errorCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(message)
                    .font(Theme.sans(12.5))
                    .foregroundStyle(Theme.danger)
                    .lineLimit(3)
                Spacer(minLength: 4)
                cancelCircleButton(identifier: "dictation-dismiss")
            }
            HStack(spacing: 8) {
                Button {
                    Task { await controller.retry() }
                } label: {
                    Text("Retry")
                        .font(Theme.sans(12, weight: .semibold))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("dictation-retry")

                providerMenuPill

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 0.5)
        )
        .accessibilityIdentifier("dictation-banner-error")
    }

    private func noticePill(_ message: String) -> some View {
        Text(message)
            .font(Theme.sans(12, weight: .medium))
            .foregroundStyle(Theme.textMuted)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular.interactive(), in: Capsule())
            .accessibilityIdentifier("dictation-notice")
    }

    private var providerShortChipLabel: String {
        switch controller.provider {
        case .localCohere:
            return controller.activeBackendSummary.map { "Cohere Nano · \($0)" } ?? "Cohere Nano"
        case .localCohere2B:
            return controller.activeBackendSummary.map { "Cohere 2B · \($0)" } ?? "Cohere 2B"
        case .desktopCohere:
            return "Cohere (Mac)"
        case .desktopCohere2B:
            return "Cohere 2B (Mac)"
        case .desktopParakeet:
            return "Parakeet (Mac)"
        case .appleSpeech:
            return "Apple Speech"
        }
    }

    private var providerMenuPill: some View {
        Menu {
            ForEach(TranscriptionProvider.allCases, id: \.rawValue) { candidate in
                Button {
                    Task { await controller.switchProvider(candidate) }
                } label: {
                    Label(
                        candidate.label,
                        systemImage: controller.provider == candidate ? "checkmark" : providerIcon(for: candidate)
                    )
                }
            }
            if let onOpenHandsFreeVoice {
                Divider()
                Button {
                    controller.cancel()
                    onOpenHandsFreeVoice()
                } label: {
                    Label("Hands-free Voice Mode…", systemImage: "waveform.circle")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(providerShortChipLabel)
                    .font(Theme.sans(11.5, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(Theme.textMuted)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(ink(0.08), in: Capsule())
        }
        .accessibilityIdentifier("dictation-provider-picker")
    }

    private func providerIcon(for provider: TranscriptionProvider) -> String {
        switch provider {
        case .localCohere, .localCohere2B: return "iphone"
        case .desktopParakeet, .desktopCohere, .desktopCohere2B: return "desktopcomputer"
        case .appleSpeech: return "mic"
        }
    }

    private func cancelCircleButton(identifier: String) -> some View {
        Button {
            controller.dismissBanner()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
                .frame(width: 26, height: 26)
                .background(ink(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cancel dictation")
        .accessibilityIdentifier(identifier)
    }
}

struct InlineDictationMicButton: View {
    let phase: InlineDictationRules.Phase
    let slidingToCancel: Bool
    var singleLine = false
    var busy = false
    let onBeginHoldOrTap: () -> Void
    let onPromoteToTap: () -> Void
    let onSlideCancelChanged: (Bool) -> Void
    let onFinish: () -> Void
    let onCancel: () -> Void

    @State private var touchStartTime: Date?
    @State private var didTriggerTouchDown = false
    @GestureState private var isPressing = false

    private var diameter: CGFloat { singleLine ? 40 : 44 }

    private var isTapRecording: Bool {
        if case .recording(.tap, _, _) = phase { return true }
        return false
    }

    private var isHoldRecording: Bool {
        if case .recording(.hold, _, _) = phase { return true }
        return false
    }

    private var isBusyPhase: Bool {
        switch phase {
        case .starting, .transcribing:
            return true
        default:
            return false
        }
    }

    private var canStartNewTake: Bool {
        switch phase {
        case .idle, .needsDownload, .error:
            return true
        case .starting, .recording, .transcribing, .downloading:
            return false
        }
    }

    var body: some View {
        Group {
            if isTapRecording {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onFinish()
                } label: {
                    micVisual
                }
                .buttonStyle(PressScaleButtonStyle(scale: 0.92))
            } else {
                micVisual
                    .contentShape(Circle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .updating($isPressing) { _, state, _ in
                                state = true
                            }
                            .onChanged { value in
                                guard !busy else { return }
                                if !didTriggerTouchDown {
                                    guard canStartNewTake else { return }
                                    didTriggerTouchDown = true
                                    touchStartTime = Date()
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    onBeginHoldOrTap()
                                    return
                                }
                                let isSliding = value.translation.width < -InlineDictationRules.slideCancelThresholdPt
                                if isSliding != slidingToCancel {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    onSlideCancelChanged(isSliding)
                                }
                            }
                            .onEnded { value in
                                let startedAt = touchStartTime
                                let wasTriggered = didTriggerTouchDown
                                touchStartTime = nil
                                didTriggerTouchDown = false
                                guard wasTriggered else { return }

                                let isSliding = value.translation.width < -InlineDictationRules.slideCancelThresholdPt || slidingToCancel
                                if isSliding {
                                    onSlideCancelChanged(false)
                                    onCancel()
                                    return
                                }
                                let heldFor = startedAt.map { Date().timeIntervalSince($0) } ?? 0
                                if heldFor >= InlineDictationRules.holdThresholdSec {
                                    onFinish()
                                } else {
                                    onPromoteToTap()
                                }
                            }
                    )
                    .onChange(of: isPressing) { _, pressing in
                        if !pressing && didTriggerTouchDown {
                            let startedAt = touchStartTime
                            touchStartTime = nil
                            didTriggerTouchDown = false
                            if slidingToCancel {
                                onSlideCancelChanged(false)
                                onCancel()
                                return
                            }
                            let heldFor = startedAt.map { Date().timeIntervalSince($0) } ?? 0
                            if case .starting = phase {
                                onPromoteToTap()
                            } else if case .recording(.hold, _, _) = phase {
                                if heldFor >= InlineDictationRules.holdThresholdSec {
                                    onFinish()
                                } else {
                                    onPromoteToTap()
                                }
                            }
                        }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityIdentifier("composer-voice")
        .accessibilityAction {
            guard !busy else { return }
            if isTapRecording || isHoldRecording {
                onFinish()
            } else if canStartNewTake {
                onBeginHoldOrTap()
                onPromoteToTap()
            }
        }
        .disabled(busy || (!canStartNewTake && !isTapRecording && !isHoldRecording))
        .onChange(of: phase) { _, next in
            switch next {
            case .idle, .needsDownload, .error, .downloading:
                touchStartTime = nil
                didTriggerTouchDown = false
            case .starting, .recording, .transcribing:
                break
            }
        }
    }

    @ViewBuilder
    private var micVisual: some View {
        Group {
            if isBusyPhase {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.text)
            } else if isTapRecording {
                Image(systemName: "stop.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            } else if isHoldRecording {
                Image(systemName: slidingToCancel ? "xmark" : "mic.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(slidingToCancel ? Theme.danger : .white)
            } else {
                Image(systemName: "mic.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
            }
        }
        .frame(width: diameter, height: diameter)
        .background(backgroundFill, in: Circle())
        .glassEffect(isTapRecording || (isHoldRecording && !slidingToCancel) ? .regular : .regular.interactive(), in: Circle())
        .scaleEffect(isHoldRecording && !slidingToCancel ? 1.12 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isHoldRecording)
        .animation(.easeOut(duration: 0.14), value: isTapRecording)
        .animation(.easeOut(duration: 0.12), value: slidingToCancel)
    }

    private var backgroundFill: AnyShapeStyle {
        if isTapRecording || (isHoldRecording && !slidingToCancel) {
            return AnyShapeStyle(Theme.danger)
        }
        if isHoldRecording && slidingToCancel {
            return AnyShapeStyle(Theme.danger.opacity(0.18))
        }
        return AnyShapeStyle(Color.clear)
    }

    private var accessibilityLabelText: String {
        switch phase {
        case .recording(.tap, _, _):
            return "Stop dictation"
        case .recording(.hold, _, _):
            return slidingToCancel ? "Release to cancel dictation" : "Recording dictation"
        case .starting, .transcribing:
            return "Transcribing dictation"
        default:
            return "Dictate prompt"
        }
    }
}
