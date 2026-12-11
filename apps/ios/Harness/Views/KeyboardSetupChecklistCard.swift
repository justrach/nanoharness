import Speech
import SwiftUI

/// Guided setup checklist and live practice field for CodeGraff Keyboard,
/// shared by onboarding and `KeyboardSetupSheet`.
struct KeyboardSetupChecklistCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var monitor = KeyboardSetupMonitor.shared
    @State private var speechPrep = KeyboardSpeechPreparation.shared
    @State private var practiceText = ""
    @State private var requestingMic = false
    @FocusState private var practiceFocused: Bool

    let cornerRadius: CGFloat
    let surface: Color
    let showsPracticeField: Bool

    private enum StepKind: Int, CaseIterable, Equatable {
        case microphone
        case keyboardAndFullAccess
        case speechModel
    }

    init(
        cornerRadius: CGFloat = 18,
        surface: Color = Theme.bg,
        showsPracticeField: Bool = true
    ) {
        self.cornerRadius = cornerRadius
        self.surface = surface
        self.showsPracticeField = showsPracticeField
    }

    private var activeStep: StepKind? {
        StepKind.allCases.first { !isComplete($0) }
    }

    private var isSpeechPreparing: Bool {
        switch speechPrep.state {
        case .checking, .downloading: true
        default: false
        }
    }

    private var speechDownloadProgress: Double? {
        if case .downloading(let progress) = speechPrep.state {
            return min(max(progress, 0), 1)
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            stepRow(
                step: .microphone,
                title: "Microphone access",
                detail: microphoneDetail
            ) {
                ctaButton(
                    title: monitor.isMicrophoneDenied ? "Open Settings" : "Continue",
                    disabled: requestingMic,
                    identifier: "setup-keyboard-mic"
                ) {
                    if monitor.isMicrophoneDenied {
                        monitor.openSystemKeyboardSettings()
                    } else {
                        Task { await requestMicrophoneAccess() }
                    }
                }
            }

            hairlineDivider

            stepRow(
                step: .keyboardAndFullAccess,
                title: "CodeGraff Keyboard & Full Access",
                detail: keyboardDetail
            ) {
                ctaButton(
                    title: "Open Settings",
                    disabled: false,
                    identifier: "setup-keyboard-settings"
                ) {
                    monitor.openSystemKeyboardSettings()
                }
            }

            hairlineDivider

            stepRow(
                step: .speechModel,
                title: "On-device speech model",
                detail: speechPrep.statusText,
                progress: speechDownloadProgress
            ) {
                if case .unavailable = speechPrep.state {
                    ctaButton(
                        title: "Retry",
                        disabled: false,
                        identifier: "setup-keyboard-speech-retry"
                    ) {
                        speechPrep.prepareIfNeeded(retry: true)
                    }
                }
            }

            if showsPracticeField {
                hairlineDivider
                practiceRow
            }
        }
        .background(surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .animation(reduceMotion ? nil : Motion.fadeQuick, value: activeStep)
        .onAppear {
            monitor.refresh()
            speechPrep.prepareIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                monitor.refresh()
                speechPrep.prepareIfNeeded()
            }
        }
        .onChange(of: monitor.isKeyboardPresentOnScreen) { wasPresent, isPresent in
            if !wasPresent && isPresent {
                Haptics.perform(.levelChange)
            }
        }
        .task(id: practiceFocused) {
            while !Task.isCancelled {
                monitor.refreshPresence()
                if !practiceFocused { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("keyboard-setup-checklist-card")
    }

    // MARK: - Rows

    private var hairlineDivider: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(height: 1)
    }

    private func stepRow<Action: View>(
        step: StepKind,
        title: String,
        detail: String,
        progress: Double? = nil,
        @ViewBuilder action: () -> Action
    ) -> some View {
        let done = isComplete(step)
        let isActive = activeStep == step
        let spinning = step == .speechModel && isSpeechPreparing

        return HStack(alignment: .top, spacing: 12) {
            stepGlyph(done: done, isActive: isActive, spinning: spinning)
                .frame(width: 22, height: 22)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.sans(15, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive ? Theme.text : Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)

                Text(detail)
                    .font(Theme.sans(12.5))
                    .foregroundStyle(isActive ? Theme.textMuted : Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)

                if let progress {
                    HStack(spacing: 8) {
                        ProgressView(value: progress)
                            .tint(Theme.accent)
                        if progress > 0.02 {
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(Theme.numeric(11.5, weight: .medium))
                                .foregroundStyle(Theme.textMuted)
                        }
                    }
                    .padding(.top, 2)
                }

                if isActive && !done {
                    action()
                        .padding(.top, 4)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(rowIdentifier(for: step))
    }

    @ViewBuilder
    private func stepGlyph(done: Bool, isActive: Bool, spinning: Bool) -> some View {
        if done {
            CheckDot(diameter: 18)
        } else if spinning {
            RingSpinner(diameter: 18, stroke: 2)
        } else if isActive {
            Circle()
                .strokeBorder(Theme.accent, lineWidth: 1.75)
                .frame(width: 18, height: 18)
        } else {
            Circle()
                .strokeBorder(
                    Theme.textFaint.opacity(0.6),
                    style: StrokeStyle(lineWidth: 1.5, dash: [3, 2.5])
                )
                .frame(width: 18, height: 18)
        }
    }

    private func ctaButton(
        title: String,
        disabled: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.sans(13.5, weight: .semibold))
                .foregroundStyle(Theme.bg)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Theme.text, in: Capsule())
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.6 : 1)
        .padding(.vertical, -6)
        .accessibilityIdentifier(identifier)
    }

    private var practiceRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                TextField("Try it here", text: $practiceText, axis: .vertical)
                    .lineLimit(1...3)
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.text)
                    .focused($practiceFocused)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("setup-keyboard-practice")

                Rectangle()
                    .fill(practiceFocused ? Theme.caret : Theme.border)
                    .frame(height: 1)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                practiceFocused = true
            }

            HStack(alignment: .center, spacing: 6) {
                Image(systemName: monitor.isKeyboardPresentOnScreen ? "checkmark.circle.fill" : "globe")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(practiceIconColor)
                    .offset(y: 0.5)

                Text(practiceStatusText)
                    .font(Theme.sans(12.5, weight: monitor.isKeyboardPresentOnScreen ? .medium : .regular))
                    .foregroundStyle(practiceStatusColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("setup-keyboard-presence-status")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    private func isComplete(_ step: StepKind) -> Bool {
        switch step {
        case .microphone:
            monitor.isMicrophoneAllowed
        case .keyboardAndFullAccess:
            monitor.isKeyboardEnabled && monitor.hasObservedFullAccess
        case .speechModel:
            speechPrep.isReady
        }
    }

    private func rowIdentifier(for step: StepKind) -> String {
        switch step {
        case .microphone: "setup-keyboard-mic-row"
        case .keyboardAndFullAccess: "setup-keyboard-settings-row"
        case .speechModel: "setup-keyboard-speech-row"
        }
    }

    private var microphoneDetail: String {
        if monitor.isMicrophoneAllowed {
            return "Ready for in-keyboard voice dictation."
        }
        if monitor.isMicrophoneDenied {
            return "Microphone is off. Enable it in iOS Settings for dictation."
        }
        return "Needed for on-device voice dictation and translation."
    }

    private var keyboardDetail: String {
        if monitor.isKeyboardEnabled && monitor.hasObservedFullAccess {
            return "Enabled with Full Access."
        }
        if monitor.isKeyboardEnabled {
            return "Keyboard added. Turn on Allow Full Access under Settings > Keyboards > CodeGraff > Allow Full Access."
        }
        return "Add CodeGraff under Settings > Keyboards > CodeGraff > Allow Full Access."
    }

    private var practiceIconColor: Color {
        if monitor.isKeyboardPresentOnScreen {
            return monitor.hasObservedFullAccess ? Theme.statusCompleted : Theme.warning
        }
        return practiceFocused ? Theme.accent : Theme.textMuted
    }

    private var practiceStatusColor: Color {
        if monitor.isKeyboardPresentOnScreen {
            return monitor.hasObservedFullAccess ? Theme.statusCompleted : Theme.warning
        }
        return Theme.textMuted
    }

    private var practiceStatusText: String {
        if monitor.isKeyboardPresentOnScreen {
            if monitor.hasObservedFullAccess {
                return "CodeGraff Keyboard active. Ready to dictate."
            }
            return "Active. Enable Full Access in Settings for mic."
        }
        if practiceFocused {
            return "Tap the Globe key below to switch to CodeGraff."
        }
        if monitor.lastSeenAt > 0 {
            return "Tap above, then press Globe to switch to CodeGraff."
        }
        return "Tap above, then press Globe to test (optional)."
    }

    private func requestMicrophoneAccess() async {
        guard !requestingMic else { return }
        requestingMic = true
        defer { requestingMic = false }

        _ = await monitor.requestMicrophonePermission()
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            _ = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { status in
                    cont.resume(returning: status)
                }
            }
        }
        monitor.refresh()
    }
}
