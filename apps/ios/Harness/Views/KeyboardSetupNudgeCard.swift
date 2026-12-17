import SwiftUI

enum KeyboardNudgeKind: Equatable {
    case hidden
    case introduction
    case resumeSetup

    static func resolve(
        isDemo: Bool,
        dismissed: Bool,
        isKeyboardEnabled: Bool,
        hasObservedFullAccess: Bool,
        isMicrophoneAllowed: Bool,
        lastSeenAt: TimeInterval
    ) -> Self {
        guard !isDemo, !dismissed,
              !(isKeyboardEnabled && hasObservedFullAccess && isMicrophoneAllowed)
        else { return .hidden }
        return !isKeyboardEnabled && lastSeenAt == 0 ? .introduction : .resumeSetup
    }
}

struct KeyboardSetupNudgeCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("kb.setupNudgeDismissed.v1") private var dismissed = false
    @State private var monitor = KeyboardSetupMonitor.shared
    @State private var speechPrep = KeyboardSpeechPreparation.shared

    private let cardRadius: CGFloat = 12

    private var kind: KeyboardNudgeKind {
        KeyboardNudgeKind.resolve(
            isDemo: model.demo != nil,
            dismissed: dismissed,
            isKeyboardEnabled: monitor.isKeyboardEnabled,
            hasObservedFullAccess: monitor.hasObservedFullAccess,
            isMicrophoneAllowed: monitor.isMicrophoneAllowed,
            lastSeenAt: monitor.lastSeenAt
        )
    }

    var body: some View {
        let kind = self.kind
        if kind != .hidden {
            Group {
                if kind == .introduction {
                    introduction
                } else {
                    resumeSetup
                }
            }
            .padding(14)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
            .listRowInsets(EdgeInsets(top: 6, leading: Theme.gutter, bottom: 8, trailing: Theme.gutter))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("keyboard-setup-nudge")
            .onAppear {
                monitor.refresh()
            }
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Meet CodeGraff Keyboard")
                        .font(Theme.sans(16, weight: .semibold, relativeTo: .headline))
                        .foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Text("Swipe to type or tap the mic to dictate in apps like Notes and Messages.")
                        .font(Theme.sans(13, relativeTo: .subheadline))
                        .foregroundStyle(Theme.textMuted)
                }
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
                dismissButton
            }

            KeyboardIntroductionHero()
            setupButton("Try the keyboard", font: Theme.sans(13.5, weight: .semibold, relativeTo: .subheadline))
        }
    }

    private var resumeSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "keyboard")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 20, height: 20)
                    .offset(y: 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Finish setting up CodeGraff Keyboard")
                        .font(Theme.sans(15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(subtitleText)
                        .font(Theme.sans(13))
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)
                dismissButton
            }

            HStack(spacing: 12) {
                setupButton("Finish Setup", font: Theme.sans(13.5, weight: .semibold))
                    .padding(.vertical, -6)

                let remaining = monitor.stepsLeft(speechReady: speechPrep.isReady)
                if remaining > 0 {
                    Text("\(remaining) step\(remaining == 1 ? "" : "s") left")
                        .font(Theme.numeric(12.5, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                }
            }
        }
    }

    private var dismissButton: some View {
        Button {
            dismissed = true
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
                .frame(width: Theme.hitTarget, height: Theme.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, -10)
        .padding(.trailing, -10)
        .accessibilityLabel("Dismiss keyboard setup prompt")
        .accessibilityIdentifier("keyboard-setup-nudge-dismiss")
    }

    private func setupButton(_ title: LocalizedStringKey, font: Font) -> some View {
        Button {
            model.showKeyboardSetup = true
        } label: {
            Text(title)
                .font(font)
                .foregroundStyle(Theme.bg)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(minHeight: 32)
                .background(Theme.text, in: Capsule())
                .frame(minWidth: Theme.hitTarget, minHeight: Theme.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityIdentifier("keyboard-setup-nudge-cta")
    }

    private var subtitleText: String {
        if !monitor.isKeyboardEnabled {
            return "Add CodeGraff Keyboard in Settings to type, swipe, and dictate in any app."
        }
        if !monitor.hasObservedFullAccess {
            return "Turn on Allow Full Access in iOS Settings so voice dictation can run."
        }
        if !monitor.isMicrophoneAllowed {
            return "Enable microphone access once so you can dictate right from the keyboard."
        }
        return "Finish preparing on-device speech and try the voice key."
    }
}
