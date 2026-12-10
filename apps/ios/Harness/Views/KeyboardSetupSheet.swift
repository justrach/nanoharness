import AVFoundation
import Speech
import SwiftUI

struct KeyboardSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var monitor = KeyboardSetupMonitor.shared
    @State private var coordinator = KeyboardDictationCoordinator.shared
    @State private var settings = KeyboardBridge.shared.settings
    @State private var micGranted = AVAudioApplication.shared.recordPermission == .granted
    @State private var speechGranted = SFSpeechRecognizer.authorizationStatus() == .authorized
    @State private var scratchText = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    stepRow(
                        number: "1",
                        title: "Add CodeGraff Keyboard",
                        detail: "Settings › General › Keyboard › Keyboards › Add New Keyboard › CodeGraff",
                        done: monitor.isKeyboardEnabled
                    )
                    stepRow(
                        number: "2",
                        title: "Allow Full Access",
                        detail: "Required inside CodeGraff Keyboard settings for voice capture, haptics, clicks, and warm Cohere handoff.",
                        done: monitor.hasObservedFullAccess
                    )
                    stepRow(
                        number: "3",
                        title: "Microphone & Speech Recognition",
                        detail: micGranted && speechGranted
                            ? "Ready for direct in-keyboard dictation."
                            : "Grant microphone & speech access once for zero-switch keyboard dictation.",
                        done: micGranted && speechGranted
                    )
                    stepRow(
                        number: "4",
                        title: "Switch via Globe key",
                        detail: "Tap or hold the 🌐 button in any app to switch to CodeGraff QWERTY + Dictation.",
                        done: monitor.lastSeenAt > 0
                    )
                } header: {
                    Text("Setup steps")
                }
                .harnessListRow()

                Section {
                    if !micGranted || !speechGranted {
                        Button {
                            Task { await requestPermissions() }
                        } label: {
                            Label("Allow Microphone & Speech", systemImage: "mic.badge.plus")
                        }
                    }

                    Button {
                        monitor.openSystemKeyboardSettings()
                    } label: {
                        Label("Open iOS Settings", systemImage: "gear")
                    }

                    Button {
                        Task {
                            await coordinator.activateWarmSession()
                            monitor.refresh()
                        }
                    } label: {
                        Label(
                            monitor.isWarmSessionActive
                                ? "Warm Cohere session active (3 min)"
                                : "Start Warm Cohere Background Session",
                            systemImage: "waveform"
                        )
                    }
                } header: {
                    Text("Actions")
                }
                .harnessListRow()

                Section {
                    Toggle("Swipe / Glide Typing", isOn: settingBinding(\.swipeTypingEnabled))
                    Toggle("Autocorrect & Suggestions", isOn: settingBinding(\.autoCorrectEnabled))
                    Toggle("Keyboard Sounds (Key Clicks)", isOn: settingBinding(\.keyClicksEnabled))
                    Picker("Key Haptics", selection: settingBinding(\.hapticStrength)) {
                        ForEach(KeyHapticStrength.allCases, id: \.self) { strength in
                            Text(strength.title).tag(strength)
                        }
                    }
                } header: {
                    Text("Keyboard feel")
                } footer: {
                    Text("Slide left from Backspace to delete word by word (slide back to restore). Hold Space to slide the cursor.")
                        .font(Theme.sans(12))
                }
                .harnessListRow()

                Section {
                    TextField("Tap here to test CodeGraff Keyboard…", text: $scratchText, axis: .vertical)
                        .lineLimit(3...6)
                        .font(Theme.sans(15))
                } header: {
                    Text("Try it here")
                }
                .harnessListRow()
            }
            .harnessGroupedList()
            .navigationTitle("CodeGraff Keyboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                monitor.refresh()
                refreshPermissions()
                settings = KeyboardBridge.shared.settings
            }
            .refreshable {
                monitor.refresh()
                refreshPermissions()
            }
        }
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

    private func refreshPermissions() {
        micGranted = AVAudioApplication.shared.recordPermission == .granted
        speechGranted = SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    private func requestPermissions() async {
        _ = await AVAudioApplication.requestRecordPermission()
        _ = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
        refreshPermissions()
    }

    private func stepRow(number: String, title: String, detail: String, done: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(done ? Theme.accent : Theme.textMuted)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.sans(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(Theme.sans(13))
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .padding(.vertical, 2)
    }
}
