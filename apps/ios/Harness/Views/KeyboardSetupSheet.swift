import SwiftUI

struct KeyboardSetupSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var monitor = KeyboardSetupMonitor.shared
    @State private var coordinator = KeyboardDictationCoordinator.shared
    @State private var speechPrep = KeyboardSpeechPreparation.shared
    @State private var settings = KeyboardBridge.shared.settings
    @State private var stats = KeyboardStatsStore.shared.snapshot(reloadFromDisk: true)
    @State private var adaptiveSummary = KeyboardBridge.shared.adaptiveTouchSummary
    @State private var learningSummary = KeyboardBridge.shared.typingLearningSummary
    @State private var showResetLearningAlert = false

    private let cardRadius: CGFloat = 12

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    KeyboardVoicePreview(
                        cornerRadius: cardRadius,
                        selectedStyle: dictationStyleBinding
                    )

                    checklistSection
                    voiceSessionSection
                    keyboardLayoutSection
                    keyboardFeelSection
                    statsSection
                }
                .frame(maxWidth: 768, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("CodeGraff Keyboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                refreshAll()
                speechPrep.prepareIfNeeded()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    refreshAll()
                    speechPrep.prepareIfNeeded()
                }
            }
            .refreshable {
                refreshAll()
                speechPrep.prepareIfNeeded(retry: true)
            }
        }
        .harnessAppearance()
    }

    // MARK: - Sections

    private var checklistSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            KeyboardSetupChecklistCard(
                cornerRadius: cardRadius,
                surface: Theme.bg,
                showsPracticeField: true
            )

            if !monitor.isMicrophoneAllowed && !monitor.isMicrophoneDenied {
                Text("CodeGraff uses the microphone when you press the voice key for on-device dictation and translation.")
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var voiceSessionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Voice session")

            sectionCard {
                Button {
                    Task {
                        await coordinator.activateWarmSession()
                        monitor.refresh()
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(monitor.isWarmSessionActive ? Theme.accent : Theme.textMuted)
                            .frame(width: 22, height: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                monitor.isWarmSessionActive
                                    ? "Warm Cohere session active"
                                    : "Start Warm Cohere Background Session"
                            )
                            .font(Theme.sans(15, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)

                            Text(
                                monitor.isWarmSessionActive
                                    ? "Stays ready in the background for 3 min"
                                    : "Pre-warm on-device speech for faster on-device dictation"
                            )
                            .font(Theme.sans(12.5))
                            .foregroundStyle(Theme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)

                        if monitor.isWarmSessionActive {
                            Text("3 min")
                                .font(Theme.numeric(11.5, weight: .semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .tintedChip(Theme.statusCompleted)
                        } else {
                            Text("Start")
                                .font(Theme.sans(13.5, weight: .semibold))
                                .foregroundStyle(TintedChipStyle.text(Theme.accent, dark: colorScheme == .dark))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressWashButtonStyle(cornerRadius: cardRadius))
                .accessibilityIdentifier("keyboard-setup-warm-session")
                hairlineDivider
                feelToggleRow(
                    "Show Live Words",
                    isOn: settingBinding(\.liveWordsOverlayEnabled),
                    identifier: "keyboard-setup-live-words-toggle"
                )
            }
        }
    }

    private var keyboardLayoutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Keyboard layout")

            sectionCard {
                feelToggleRow(
                    "Number Row",
                    isOn: settingBinding(\.numberRowEnabled),
                    identifier: "keyboard-setup-number-row-toggle"
                )
                hairlineDivider
                feelToggleRow(
                    "Comma & Period Keys",
                    isOn: settingBinding(\.commaPeriodKeysEnabled),
                    identifier: "keyboard-setup-comma-period-toggle"
                )
                hairlineDivider
                feelToggleRow(
                    "Quick Accents",
                    isOn: settingBinding(\.quickAccentsEnabled),
                    identifier: "keyboard-setup-quick-accents-toggle"
                )
                hairlineDivider
                HStack(spacing: 12) {
                    Text("Key Colors")
                        .font(Theme.sans(15))
                        .foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    Picker("Key Colors", selection: settingBinding(\.keyColorTheme)) {
                        ForEach(KeyboardColorTheme.allCases, id: \.self) { theme in
                            Label {
                                Text(theme.title)
                            } icon: {
                                Circle()
                                    .fill(Color(uiColor: theme.swatchColor))
                            }
                            .tag(theme)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(Theme.textMuted)
                    .accessibilityIdentifier("keyboard-setup-key-colors-picker")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .frame(minHeight: 44)
                hairlineDivider
                HStack(spacing: 12) {
                    Text("One-Handed Mode")
                        .font(Theme.sans(15))
                        .foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    Picker("One-Handed Mode", selection: settingBinding(\.handedness)) {
                        ForEach(KeyboardHandedness.allCases, id: \.self) { side in
                            Text(side.title).tag(side)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(Theme.textMuted)
                    .accessibilityIdentifier("keyboard-setup-handedness-picker")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .frame(minHeight: 44)
            }
        }
    }

    private var keyboardFeelSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Keyboard feel")

            sectionCard {
                feelToggleRow(
                    "Swipe / Glide Typing",
                    isOn: settingBinding(\.swipeTypingEnabled),
                    identifier: "keyboard-setup-swipe-toggle"
                )
                hairlineDivider
                feelToggleRow(
                    "Autocorrect & Suggestions",
                    isOn: settingBinding(\.autoCorrectEnabled),
                    identifier: "keyboard-setup-autocorrect-toggle"
                )
                hairlineDivider
                feelToggleRow(
                    "Smart Quotes & Dashes",
                    isOn: settingBinding(\.smartPunctuationEnabled),
                    identifier: "keyboard-setup-smart-punctuation-toggle"
                )
                hairlineDivider
                feelToggleRow(
                    "Emoji Suggestions",
                    isOn: settingBinding(\.emojiSuggestionsEnabled),
                    identifier: "keyboard-setup-emoji-suggestions-toggle"
                )
                hairlineDivider
                feelToggleRow(
                    "Smart Key Targets",
                    isOn: settingBinding(\.dynamicKeyTargetsEnabled),
                    identifier: "keyboard-setup-dynamic-targets-toggle"
                )
                hairlineDivider
                feelToggleRow(
                    "Learn How I Type",
                    isOn: settingBinding(\.adaptiveTypingEnabled),
                    identifier: "keyboard-setup-adaptive-typing-toggle"
                )
                if settings.adaptiveTypingEnabled
                    || adaptiveSummary.taps > 0
                    || learningSummary.fixes > 0
                    || learningSummary.words > 0 {
                    hairlineDivider
                    learningStatusRow
                }
                hairlineDivider
                feelToggleRow(
                    "Two-Thumb Selection",
                    isOn: settingBinding(\.twoThumbSelectionEnabled),
                    identifier: "keyboard-setup-two-thumb-toggle"
                )
                hairlineDivider
                feelToggleRow(
                    "Keyboard Sounds (Key Clicks)",
                    isOn: settingBinding(\.keyClicksEnabled),
                    identifier: "keyboard-setup-clicks-toggle"
                )
                hairlineDivider
                HStack(spacing: 12) {
                    Text("Key Haptics")
                        .font(Theme.sans(15))
                        .foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    Picker("Key Haptics", selection: settingBinding(\.hapticStrength)) {
                        ForEach(KeyHapticStrength.allCases, id: \.self) { strength in
                            Text(strength.title).tag(strength)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(Theme.textMuted)
                    .accessibilityIdentifier("keyboard-setup-haptics-picker")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .frame(minHeight: 44)
            }

            Text("Autocorrect uses surrounding words and retroactive repair on prose fields. Smart Key Targets adapts hit borders to the likelier next letter. Learn How I Type adjusts to your touch patterns, swipe phrasing, and common fixes on device.")
                .font(Theme.sans(12))
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
        .alert("Reset typing learning?", isPresented: $showResetLearningAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                KeyboardBridge.shared.resetTypingLearning()
                adaptiveSummary = (0, false)
                learningSummary = (0, 0, 0)
            }
        } message: {
            Text("Clears learned touch offsets, personal typo fixes, and word predictions from this device.")
        }
    }

    private var statsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Stats & portability")

            sectionCard {
                NavigationLink {
                    KeyboardStatsView()
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keyboard Stats & Backup")
                                .font(Theme.sans(15, weight: .medium))
                                .foregroundStyle(Theme.text)

                            HStack(spacing: 4) {
                                Text("\(stats.totalWords) words")
                                    .font(Theme.numeric(12))
                                Text("·")
                                    .font(Theme.sans(12))
                                Text("\(stats.totals.dictationSessions) dictations")
                                    .font(Theme.numeric(12))
                                Text("·")
                                    .font(Theme.sans(12))
                                Text("save to Files or CSV")
                                    .font(Theme.sans(12))
                            }
                            .foregroundStyle(Theme.textMuted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        }

                        Spacer(minLength: 8)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.textFaint)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressWashButtonStyle(cornerRadius: cardRadius))
                .accessibilityIdentifier("keyboard-setup-stats-link")
            }
        }
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(Theme.sans(12, weight: .semibold))
            .foregroundStyle(Theme.textMuted)
            .padding(.horizontal, 4)
    }

    private func sectionCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(height: 1)
    }

    private func feelToggleRow(_ title: String, isOn: Binding<Bool>, identifier: String) -> some View {
        Toggle(title, isOn: isOn)
            .font(Theme.sans(15))
            .foregroundStyle(Theme.text)
            .tint(Theme.accent)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .accessibilityIdentifier(identifier)
    }

    private var dictationStyleBinding: Binding<DictationStyleChoice> {
        Binding(
            get: { DictationStyleChoice.from(settings: settings) },
            set: { newChoice in
                newChoice.apply(to: &settings)
                KeyboardBridge.shared.updateSettings { newChoice.apply(to: &$0) }
            }
        )
    }

    private func settingBinding<T>(_ keyPath: WritableKeyPath<KeyboardDictationSettings, T>) -> Binding<T> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                settings[keyPath: keyPath] = newValue
                KeyboardBridge.shared.updateSettings { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    private var learningStatusRow: some View {
        HStack(spacing: 12) {
            NavigationLink {
                TypingInsightsView()
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            adaptiveSummary.active
                                ? "Personalized touch active"
                                : "Adapting to your taps · \(min(adaptiveSummary.taps, AdaptiveTouchModel.activeTaps))/\(AdaptiveTouchModel.activeTaps) taps"
                        )
                        .font(Theme.sans(13.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 4) {
                            Text("Typing Insights")
                                .font(Theme.sans(12))
                            if learningSummary.fixes > 0 {
                                Text("·")
                                    .font(Theme.sans(12))
                                Text("\(learningSummary.fixes) \(learningSummary.fixes == 1 ? "fix" : "fixes")")
                                    .font(Theme.numeric(12))
                            }
                            if learningSummary.words > 0 {
                                Text("·")
                                    .font(Theme.sans(12))
                                Text("\(learningSummary.words) \(learningSummary.words == 1 ? "word" : "words")")
                                    .font(Theme.numeric(12))
                            }
                        }
                        .foregroundStyle(Theme.textMuted)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textFaint)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("keyboard-setup-typing-insights-link")

            Button("Reset") {
                showResetLearningAlert = true
            }
            .font(Theme.sans(13.5, weight: .semibold))
            .foregroundStyle(.red)
            .accessibilityIdentifier("keyboard-setup-reset-learning")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }

    private func refreshAll() {
        monitor.refresh()
        TypingLearningStore.shared.reloadFromDisk()
        settings = KeyboardBridge.shared.settings
        stats = KeyboardStatsStore.shared.snapshot(reloadFromDisk: true)
        adaptiveSummary = KeyboardBridge.shared.adaptiveTouchSummary
        learningSummary = KeyboardBridge.shared.typingLearningSummary
    }
}
