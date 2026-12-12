// Settings: opened from the gear on Home for how the app looks and behaves.
// The account (usage, sign out, deletion) is Profile, behind the person button.

import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PhoneSplit.storageKey) private var phoneSplitRaw = PhoneSplit.off.rawValue
    @AppStorage(HomeUiMode.storageKey) private var uiModeRaw = HomeUiMode.zen.rawValue
    @AppStorage(HomeMovingPart.overridesStorageKey) private var uiPartOverridesRaw = ""
    @AppStorage(ActivitySleepRules.archiveAfterKey) private var archiveAfterDays: Int = 0
    @AppStorage(TranscriptionProvider.storageKey) private var transcriptionProviderRaw = TranscriptionProvider.desktopParakeet.rawValue
    @AppStorage(Haptics.storageKey) private var hapticsEnabled = true
    @State private var selectedAppIcon = AppIconChoice.from(alternateIconName: UIApplication.shared.alternateIconName)
    /// Opens straight onto Crash reports (the `-sheet crashreports` rig).
    @State private var showCrashReports: Bool
    /// The first-run setup, opened again from Agents.
    @State private var replaySetup = false
    @State private var showKeyboardSetup = false
    @State private var keyboardMonitor = KeyboardSetupMonitor.shared
    @State private var speechPrep = KeyboardSpeechPreparation.shared
    @State private var keyboardWordCount = KeyboardStatsStore.shared.snapshot(reloadFromDisk: true).totalWords
    /// Screenshot rig: `-demo -open-autonomy` opens on Agents > Autonomy.
    @State private var showAutonomy = ProcessInfo.processInfo.arguments.contains("-demo")
        && ProcessInfo.processInfo.arguments.contains("-open-autonomy")
    /// Screenshot rig: `-demo -open-notifications` opens on Notifications.
    @State private var showNotifications = ProcessInfo.processInfo.arguments.contains("-demo")
        && ProcessInfo.processInfo.arguments.contains("-open-notifications")

    init(openCrashReports: Bool = false) {
        _showCrashReports = State(initialValue: openCrashReports)
    }

    /// "Codegraff · System", or the two variant names when light and dark
    /// come from different families.
    private var themeSummary: String {
        let store = ThemeStore.shared
        let family = { (id: String) -> String? in
            guard let familyId = store.catalog.variant(id)?.familyId else { return nil }
            return store.catalog.families.first { $0.id == familyId }?.name
        }
        let light = family(store.selectedId(for: .light))
        let dark = family(store.selectedId(for: .dark))
        let name = light == dark ? (light ?? store.active.name) : store.active.name
        return store.isMatchingDesktop ? "\(name) · Desktop" : "\(name) · \(store.mode.label)"
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Appearance") {
                    NavigationLink {
                        AppearanceView()
                    } label: {
                        LabeledContent("Theme", value: themeSummary)
                    }
                    .accessibilityIdentifier("settings-appearance")
                }
                .harnessListRow()

                if UIApplication.shared.supportsAlternateIcons {
                    Section("App Icon") {
                        ForEach(AppIconChoice.allCases) { choice in
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                selectedAppIcon = choice
                                choice.apply()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(choice.previewAssetName)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 40, height: 40)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(Theme.border, lineWidth: 1)
                                        )
                                    Text(choice.label)
                                        .font(Theme.sans(15))
                                        .foregroundStyle(Theme.text)
                                    Spacer(minLength: 8)
                                    if selectedAppIcon == choice {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("settings-app-icon-\(choice.rawValue)")
                        }
                    }
                    .harnessListRow()
                }

                // The desktop's Haptic feedback: the tap a dragged slider or dial gives as it lands on a level.
                Section {
                    Toggle("Haptic feedback", isOn: $hapticsEnabled)
                        .accessibilityIdentifier("settings-haptics")
                } footer: {
                    Text("A tap when a slider or dial you drag snaps into place.")
                }
                .harnessListRow()

                Section("CodeGraff Keyboard") {
                    Button {
                        showKeyboardSetup = true
                    } label: {
                        LabeledContent {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(keyboardSummaryDotColor)
                                    .frame(width: 6, height: 6)
                                Text(keyboardSummary)
                                    .font(Theme.sans(14))
                                    .foregroundStyle(Theme.textMuted)
                            }
                        } label: {
                            Text("Keyboard setup")
                                .font(Theme.sans(15))
                                .foregroundStyle(Theme.text)
                        }
                    }
                    .foregroundStyle(Theme.text)
                    .accessibilityIdentifier("settings-keyboard-setup")

                    NavigationLink {
                        KeyboardStatsView()
                    } label: {
                        LabeledContent {
                            Text("\(keyboardWordCount) words")
                                .font(Theme.numeric(14))
                                .foregroundStyle(Theme.textMuted)
                        } label: {
                            Text("Keyboard Stats & Backup")
                                .font(Theme.sans(15))
                                .foregroundStyle(Theme.text)
                        }
                    }
                    .accessibilityIdentifier("settings-keyboard-stats")
                }
                .harnessListRow()

                Section("Sessions") {
                    Picker("Archive Idle Chats", selection: $archiveAfterDays) {
                        ForEach(ActivitySleepRules.archiveAfterChoices, id: \.self) { days in
                            Text(ActivitySleepRules.archiveAfterLabel(days)).tag(days)
                        }
                    }
                    .accessibilityIdentifier("settings-archive-idle")
                }
                .harnessListRow()

                Section("Notifications") {
                    NavigationLink {
                        NotificationsView()
                    } label: {
                        Text("Session notifications")
                    }
                    .accessibilityIdentifier("settings-notifications")
                }
                .harnessListRow()

                Section("Agents") {
                    NavigationLink {
                        AutonomyView()
                    } label: {
                        Text("Autonomy")
                    }
                    .accessibilityIdentifier("settings-autonomy")
                    NavigationLink {
                        CompactionView()
                    } label: {
                        Text("Graff compaction")
                    }
                    .accessibilityIdentifier("settings-compaction")
                    NavigationLink {
                        VoiceTranscriptionView()
                    } label: {
                        LabeledContent(
                            "Transcription",
                            value: VoiceTranscriptionRules.resolveProvider(storedRaw: transcriptionProviderRaw).label
                        )
                    }
                    .accessibilityIdentifier("settings-transcription")
                    Button("Replay setup") { replaySetup = true }
                        .foregroundStyle(Theme.text)
                        .accessibilityIdentifier("settings-replay-setup")
                }
                .harnessListRow()

                // The Codegraff account a computer is signed in with: its cloud
                // sandboxes and GitHub CI runners, as the desktop's Settings shows them.
                Section("Codegraff") {
                    NavigationLink {
                        CloudSandboxesView()
                    } label: {
                        Text("Cloud sandboxes")
                    }
                    .accessibilityIdentifier("settings-cloud-sandboxes")
                    NavigationLink {
                        GithubCIView()
                    } label: {
                        Text("GitHub CI")
                    }
                    .accessibilityIdentifier("settings-github-ci")
                }
                .harnessListRow()

                Section("Devices") {
                    NavigationLink {
                        DirectControlPairingView()
                    } label: {
                        Text("Pair a device")
                    }
                    .accessibilityIdentifier("settings-pair-device")

                    // Only Macs run iOS Simulators. Pairing isn't Mac-specific.
                    if !model.simulatorMacs.isEmpty {
                        NavigationLink {
                            SimulatorsView()
                        } label: {
                            Text("Simulators")
                        }
                        .accessibilityIdentifier("settings-simulators")
                    }
                }
                .harnessListRow()

                // Shown on every device: the choice applies whenever the window is narrow (a phone, iPhone Duo's
                // outer display, a narrow iPad window). Wide windows always show the list beside the session.
                Section {
                    let profile = HomeHierarchyProfile.resolved(baseModeRaw: uiModeRaw, overridesRaw: uiPartOverridesRaw)
                    Picker("Experience mode", selection: Binding(
                        get: { profile.effectiveMode.rawValue },
                        set: { raw in
                            let preset = HomeListControls.applyPreset(HomeUiMode(rawValue: raw) ?? .zen)
                            uiModeRaw = preset.modeRaw
                            uiPartOverridesRaw = preset.overridesRaw
                        }
                    )) {
                        Text("Zen").tag(HomeUiMode.zen.rawValue)
                        Text("Developer").tag(HomeUiMode.developer.rawValue)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings-ui-mode")

                    ForEach(HomeMovingPart.allCases) { part in
                        Toggle(isOn: Binding(
                            get: { profile.partEnabled(part) },
                            set: { on in
                                uiPartOverridesRaw = HomeListControls.setMovingPart(
                                    part,
                                    on: on,
                                    overridesRaw: uiPartOverridesRaw
                                )
                            }
                        )) {
                            Label(part.label, systemImage: part.symbol)
                        }
                        .accessibilityIdentifier("settings-part-\(part.rawValue)")
                    }

                    // Through `stored`, so a value saved before Stacked was removed shows as Auto, not blank.
                    Picker("Split view", selection: Binding(get: { PhoneSplit.stored(phoneSplitRaw).rawValue },
                                                            set: { phoneSplitRaw = $0 })) {
                        ForEach(PhoneSplit.allCases) { mode in
                            Text(mode.label).tag(mode.rawValue)
                        }
                    }
                    .accessibilityIdentifier("settings-phone-split")
                } header: {
                    Text("Layout")
                } footer: {
                    Text("Switch everything at once with Zen (all off) or Developer (all on), or turn individual hierarchy controls on and off independently.")
                }
                .harnessListRow()

                Section("Diagnostics") {
                    NavigationLink {
                        ConnectionView()
                    } label: {
                        LabeledContent("Connection", value: model.connectionReport().registry)
                    }
                    .accessibilityIdentifier("settings-connection")
                    NavigationLink {
                        PerformanceView()
                    } label: {
                        LabeledContent {
                            if let startupMs = Perf.shared.startupMs {
                                Text("Started in \(startupMs) ms")
                                    .font(Theme.numeric(14))
                                    .foregroundStyle(Theme.textMuted)
                            }
                        } label: {
                            Text("Performance")
                                .font(Theme.sans(15))
                                .foregroundStyle(Theme.text)
                        }
                    }
                    .accessibilityIdentifier("settings-performance")
                    NavigationLink {
                        CrashReportsView()
                    } label: {
                        Text("Crash reports")
                    }
                    .accessibilityIdentifier("settings-crash-reports")
                }
                .harnessListRow()

                Section("About") {
                    LabeledContent("CodeGraff", value: "by Standard Harness")
                    LabeledContent {
                        Text(version)
                            .font(Theme.numeric(14))
                            .foregroundStyle(Theme.textMuted)
                    } label: {
                        Text("Version")
                            .font(Theme.sans(15))
                            .foregroundStyle(Theme.text)
                    }
                    Link("Privacy policy", destination: Endpoints.privacyURL)
                    Link("Help and feedback", destination: Endpoints.supportURL)
                    Link("Email support", destination: Endpoints.supportEmailURL)
                }
                .harnessListRow()
            }
            .harnessGroupedList()
            .navigationTitle("Settings")
            .onAppear {
                selectedAppIcon = AppIconChoice.from(alternateIconName: UIApplication.shared.alternateIconName)
                refreshKeyboardState()
            }
            .onChange(of: showKeyboardSetup) { _, isShowing in
                if !isShowing {
                    refreshKeyboardState()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    refreshKeyboardState()
                }
            }
            .navigationDestination(isPresented: $showCrashReports) { CrashReportsView() }
            .navigationDestination(isPresented: $showAutonomy) { AutonomyView() }
            .navigationDestination(isPresented: $showNotifications) { NotificationsView() }
            .sheet(isPresented: $showKeyboardSetup) {
                KeyboardSetupSheet()
                    .harnessAppearance()
                    .tint(Theme.text)
            }
            .fullScreenCover(isPresented: $replaySetup) {
                OnboardingView { replaySetup = false }
                    .environment(model)
                    .harnessAppearance()
                    .tint(Theme.text)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .harnessAppearance()
    }

    private var keyboardSummaryDotColor: Color {
        keyboardMonitor.isFullyConfigured(speechReady: speechPrep.isReady)
            ? Theme.statusCompleted
            : Theme.accent
    }

    private func refreshKeyboardState() {
        keyboardMonitor.refresh()
        keyboardWordCount = KeyboardStatsStore.shared.snapshot(reloadFromDisk: true).totalWords
    }

    private var keyboardSummary: String {
        if keyboardMonitor.isFullyConfigured(speechReady: speechPrep.isReady) {
            return "Ready"
        }
        if !keyboardMonitor.isKeyboardEnabled {
            return "Not enabled"
        }
        if !keyboardMonitor.hasObservedFullAccess {
            return "Needs Full Access"
        }
        if !keyboardMonitor.isMicrophoneAllowed {
            return "Needs Mic"
        }
        return "Preparing"
    }
}
