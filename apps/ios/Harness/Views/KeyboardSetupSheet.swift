import SwiftUI

struct KeyboardSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var monitor = KeyboardSetupMonitor.shared
    @State private var coordinator = KeyboardDictationCoordinator.shared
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
                        detail: "Required inside CodeGraff Keyboard settings for voice capture and warm Cohere handoff.",
                        done: monitor.hasObservedFullAccess
                    )
                    stepRow(
                        number: "3",
                        title: "Switch via Globe key",
                        detail: "Tap or hold the 🌐 button in any app to switch to CodeGraff QWERTY + Dictation.",
                        done: monitor.lastSeenAt > 0
                    )
                } header: {
                    Text("Setup steps")
                }
                .harnessListRow()

                Section {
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
            .onAppear { monitor.refresh() }
            .refreshable { monitor.refresh() }
        }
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
