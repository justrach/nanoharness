import SwiftUI
import UIKit

struct HexDictationBar: View {
    let dictation: KeyboardLocalDictation
    let hasFullAccess: Bool

    var body: some View {
        HStack(spacing: 8) {
            switch dictation.phase {
            case .idle:
                idleBar
            case .starting, .recording:
                activeRecordingBar
            case .transcribing, .translating:
                processingBar
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    @ViewBuilder
    private var idleBar: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            dictation.handleMicTap(hasFullAccess: hasFullAccess)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dictation.isWarmHostReady ? Color.green : Color.accentColor)
                    .frame(width: 7, height: 7)
                Image(systemName: "mic.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text(dictation.isWarmHostReady ? "Cohere Ready" : "Dictate")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
        }
        .buttonStyle(.plain)

        let target = TranslationTarget.find(code: dictation.settings.translateTargetCode)
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            dictation.toggleTranslate()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "translate")
                    .font(.system(size: 12, weight: .medium))
                Text(dictation.settings.translateEnabled ? target.badge : "Translate Off")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(dictation.settings.translateEnabled ? Color.white : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                dictation.settings.translateEnabled ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                in: Capsule()
            )
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                dictation.cycleTranslateTarget()
            }
        )
        .buttonStyle(.plain)

        if dictation.settings.translateEnabled {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                dictation.cycleTranslateTarget()
            } label: {
                Text(target.shortCode)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }
            .buttonStyle(.plain)
        }

        Spacer(minLength: 4)

        if let banner = dictation.bannerMessage {
            Button {
                if dictation.showOpenSettingsAction {
                    dictation.openKeyboardSetupInHostApp()
                } else {
                    dictation.dismissBanner()
                }
            } label: {
                Text(banner)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.orange)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                dictation.openKeyboardSetupInHostApp()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.secondary)
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
    }

    private var activeRecordingBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                WaveformBars(level: dictation.liveLevel)
                Text("Listening")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary)
            }
            Spacer(minLength: 4)
            Button("Cancel") {
                dictation.cancel()
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            .buttonStyle(.plain)

            Button("Done") {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                dictation.handleMicTap(hasFullAccess: hasFullAccess)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor, in: Capsule())
            .buttonStyle(.plain)
        }
    }

    private var processingBar: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(dictation.phase == .translating ? "Translating…" : "Transcribing…")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.primary)
            Spacer()
            Button("Cancel") {
                dictation.cancel()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.secondary)
            .buttonStyle(.plain)
        }
    }
}

private struct WaveformBars: View {
    let level: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.06)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<9, id: \.self) { i in
                    let norm = Double(i) - 4.0
                    let bell = 0.35 + 0.65 * exp(-0.18 * norm * norm)
                    let pulse = 0.65 + 0.35 * sin(t * 7.0 + Double(i) * 0.9)
                    let h = max(4, 18 * min(1, 0.14 + level * bell * pulse))
                    Capsule()
                        .fill(Color.primary.opacity(0.85))
                        .frame(width: 2.5, height: h)
                }
            }
            .frame(height: 20)
        }
    }
}
