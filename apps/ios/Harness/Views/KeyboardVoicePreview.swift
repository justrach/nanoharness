import SwiftUI
import UIKit

/// Tactile, flat preview of the CodeGraff Keyboard strip, voice dictation button,
/// and live Dictation Style selector (`Polished`, `Clean`, `Lowercase`).
struct KeyboardVoicePreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var monitor = KeyboardSetupMonitor.shared
    @State private var storedStyle = DictationStyleChoice.from(settings: KeyboardBridge.shared.settings)
    @State private var sampleIndex = 0
    @State private var voicePulseActive = false
    @State private var pulseTask: Task<Void, Never>?

    let cornerRadius: CGFloat
    private let selectedStyleBinding: Binding<DictationStyleChoice>?
    private let onStyleChange: ((DictationStyleChoice) -> Void)?

    private struct SamplePhrase {
        let base: String
        let suggestions: [String]
    }

    private static let samples: [SamplePhrase] = [
        SamplePhrase(base: "Ship the fix tonight", suggestions: ["Ship", "tonight", "merge"]),
        SamplePhrase(base: "Run the tests before merge", suggestions: ["Run", "before", "merge"]),
        SamplePhrase(base: "Open a pull request", suggestions: ["Open", "pull", "request"]),
    ]

    private static let topRowKeys = ["Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"]

    init(
        cornerRadius: CGFloat = 18,
        selectedStyle: Binding<DictationStyleChoice>? = nil,
        onStyleChange: ((DictationStyleChoice) -> Void)? = nil
    ) {
        self.cornerRadius = cornerRadius
        self.selectedStyleBinding = selectedStyle
        self.onStyleChange = onStyleChange
    }

    private var activeStyle: DictationStyleChoice {
        selectedStyleBinding?.wrappedValue ?? storedStyle
    }

    private var currentSample: SamplePhrase {
        Self.samples[sampleIndex % Self.samples.count]
    }

    private var previewText: String {
        Self.formattedSample(currentSample.base, style: activeStyle)
    }

    private var previewWordCount: Int {
        currentSample.base.split(whereSeparator: \.isWhitespace).count
    }

    private var isVoiceHighlighted: Bool {
        monitor.isKeyboardPresentOnScreen || voicePulseActive
    }

    private var isVoiceWarmOrActive: Bool {
        isVoiceHighlighted || monitor.isWarmSessionActive
    }

    private var segmentRadius: CGFloat {
        concentricRadius(outer: cornerRadius, border: 1, padding: 6)
    }

    var body: some View {
        VStack(spacing: 0) {
            dictatedMessageBand
            hairlineDivider
            miniKeyboardDeckBand
            hairlineDivider
            styleSelectorBand
        }
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onAppear {
            syncStyleFromBridge()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                syncStyleFromBridge()
            }
        }
        .onDisappear {
            pulseTask?.cancel()
            pulseTask = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("keyboard-voice-preview")
    }

    // MARK: - Subviews

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(height: 1)
    }

    private var dictatedMessageBand: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                Text(statusLabel)
                    .font(Theme.sans(11.5, weight: .medium))
                    .foregroundStyle(statusTextColor)
                    .lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Text("\(previewWordCount) words")
                        .font(Theme.numeric(11.5, weight: .medium))
                    Text("·")
                        .font(Theme.sans(11.5))
                    Text(styleEffectLabel(activeStyle))
                        .font(Theme.sans(11.5))
                }
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
            }

            HStack(alignment: .center, spacing: 2) {
                Text(previewText)
                    .font(Theme.sans(16, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(reduceMotion ? .identity : .opacity)
                    .accessibilityIdentifier("keyboard-preview-text")
                RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                    .fill(Theme.caret)
                    .frame(width: 1.5, height: 17)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.bg)
    }

    private var miniKeyboardDeckBand: some View {
        VStack(spacing: 4) {
            suggestionAndVoiceStrip
            compactKeyRows
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.surface)
    }

    private var suggestionAndVoiceStrip: some View {
        let chips = displayedSuggestions
        return HStack(spacing: 4) {
            ForEach(Array(chips.enumerated()), id: \.offset) { idx, word in
                if idx > 0 {
                    Rectangle()
                        .fill(Theme.border)
                        .frame(width: 1, height: 14)
                        .opacity(idx == 1 || idx == 2 ? 0 : 1)
                }
                Text(word)
                    .font(Theme.sans(12.5, weight: idx == 1 ? .semibold : .regular))
                    .foregroundStyle(idx == 1 ? Theme.text : Theme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .background(
                        idx == 1 ? Theme.bg : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay {
                        if idx == 1 {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Theme.border, lineWidth: 1)
                        }
                    }
            }

            voiceTriggerButton
        }
        .frame(height: 28)
    }

    private var voiceTriggerButton: some View {
        let isDark = colorScheme == .dark
        let fill = isVoiceHighlighted
            ? TintedChipStyle.fill(Theme.accent, dark: isDark)
            : Theme.bg
        let border = isVoiceHighlighted ? Theme.accent : Theme.border
        let iconColor = isVoiceWarmOrActive ? Theme.accent : Theme.text

        return Button {
            cycleSamplePhrase()
        } label: {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(fill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(border, lineWidth: 1)
                    )
                    .overlay {
                        Image(systemName: isVoiceWarmOrActive ? "waveform" : "mic.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(iconColor)
                    }
                    .frame(width: 38, height: 26)

                if monitor.isKeyboardPresentOnScreen {
                    Circle()
                        .fill(Theme.statusCompleted)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(Theme.surface, lineWidth: 1))
                        .offset(x: 2, y: -2)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .padding(.vertical, -8)
        .padding(.trailing, -3)
        .accessibilityLabel("Preview voice dictation phrase")
        .accessibilityValue(previewText)
        .accessibilityIdentifier("keyboard-voice-preview-key")
    }

    private var compactKeyRows: some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                ForEach(Self.topRowKeys, id: \.self) { letter in
                    Text(letter)
                        .font(Theme.sans(10.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .frame(height: 18)
                        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Theme.border, lineWidth: 1)
                        )
                }
            }

            HStack(spacing: 4) {
                keyCapLabel(width: 38) {
                    Text("123")
                        .font(Theme.numeric(10, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                }
                keyCapLabel(width: 30) {
                    Image(systemName: "globe")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                }
                Text("CodeGraff")
                    .font(Theme.sans(10.5, weight: .medium))
                    .foregroundStyle(Theme.textMuted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 18)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                keyCapLabel(width: 44) {
                    Image(systemName: "return")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }
            }
        }
    }

    private func keyCapLabel<Content: View>(width: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(width: width, height: 18)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
    }

    private var styleSelectorBand: some View {
        HStack(spacing: 4) {
            ForEach(DictationStyleChoice.allCases, id: \.self) { choice in
                let selected = activeStyle == choice
                Button {
                    selectStyle(choice)
                } label: {
                    Text(shortStyleTitle(choice))
                        .font(Theme.sans(13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.bg : Theme.textMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(
                            selected ? Theme.text : Color.clear,
                            in: RoundedRectangle(cornerRadius: segmentRadius, style: .continuous)
                        )
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -7)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("keyboard-style-\(choice.rawValue)")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(Theme.bg)
    }

    // MARK: - Helpers

    private var statusDotColor: Color {
        if monitor.isKeyboardPresentOnScreen { return Theme.statusCompleted }
        if isVoiceWarmOrActive { return Theme.accent }
        return Theme.textFaint
    }

    private var statusTextColor: Color {
        if monitor.isKeyboardPresentOnScreen { return Theme.statusCompleted }
        if isVoiceWarmOrActive { return Theme.accent }
        return Theme.textMuted
    }

    private var statusLabel: String {
        if monitor.isKeyboardPresentOnScreen { return "Live on screen" }
        if voicePulseActive { return "Preview updated" }
        if monitor.isWarmSessionActive { return "Warm voice ready" }
        return "CodeGraff Voice"
    }

    private var displayedSuggestions: [String] {
        let raw = currentSample.suggestions
        guard activeStyle == .lowercase else { return raw }
        return raw.map { $0.lowercased() }
    }

    private func shortStyleTitle(_ choice: DictationStyleChoice) -> String {
        switch choice {
        case .polished: "Polished"
        case .clean: "Clean"
        case .lowercase: "Lowercase"
        }
    }

    private func styleEffectLabel(_ choice: DictationStyleChoice) -> String {
        switch choice {
        case .polished: "Punctuated"
        case .clean: "No period"
        case .lowercase: "Lowercase"
        }
    }

    private static func formattedSample(_ base: String, style: DictationStyleChoice) -> String {
        switch style {
        case .polished: "\(base)."
        case .clean: base
        case .lowercase: base.lowercased()
        }
    }

    private func concentricRadius(outer: CGFloat, border: CGFloat, padding: CGFloat) -> CGFloat {
        max(0, outer - border - padding)
    }

    private func syncStyleFromBridge() {
        let latest = DictationStyleChoice.from(settings: KeyboardBridge.shared.settings)
        storedStyle = latest
        if let selectedStyleBinding, selectedStyleBinding.wrappedValue != latest {
            selectedStyleBinding.wrappedValue = latest
        }
    }

    private func selectStyle(_ choice: DictationStyleChoice) {
        guard choice != activeStyle else { return }
        Haptics.perform(.levelChange)
        withAnimation(reduceMotion ? nil : Motion.press) {
            storedStyle = choice
            selectedStyleBinding?.wrappedValue = choice
        }
        KeyboardBridge.shared.updateSettings { choice.apply(to: &$0) }
        onStyleChange?(choice)
    }

    private func cycleSamplePhrase() {
        Haptics.perform(.levelChange)
        pulseTask?.cancel()
        withAnimation(reduceMotion ? nil : Motion.fadeQuick) {
            sampleIndex = (sampleIndex + 1) % Self.samples.count
            voicePulseActive = true
        }
        pulseTask = Task {
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : Motion.fadeQuick) {
                voicePulseActive = false
            }
        }
    }
}
