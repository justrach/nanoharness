import SwiftUI

struct KeyboardSetupNudgeCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("kb.setupNudgeDismissed.v1") private var dismissed = false
    @State private var monitor = KeyboardSetupMonitor.shared
    @State private var speechPrep = KeyboardSpeechPreparation.shared

    private let cardRadius: CGFloat = 12

    var shouldShow: Bool {
        model.demo == nil &&
        !dismissed &&
        !(monitor.isKeyboardEnabled && monitor.hasObservedFullAccess && monitor.isMicrophoneAllowed)
    }

    var body: some View {
        if shouldShow {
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

                HStack(spacing: 12) {
                    Button {
                        model.showKeyboardSetup = true
                    } label: {
                        Text("Finish Setup")
                            .font(Theme.sans(13.5, weight: .semibold))
                            .foregroundStyle(Theme.bg)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(Theme.text, in: Capsule())
                            .frame(minWidth: Theme.hitTarget, minHeight: Theme.hitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .padding(.vertical, -6)
                    .accessibilityIdentifier("keyboard-setup-nudge-cta")

                    let remaining = monitor.stepsLeft(speechReady: speechPrep.isReady)
                    if remaining > 0 {
                        Text("\(remaining) step\(remaining == 1 ? "" : "s") left")
                            .font(Theme.numeric(12.5, weight: .medium))
                            .foregroundStyle(Theme.textMuted)
                    }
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
