// Harness for iOS — a viewport onto the harness mesh. The phone is a peer
// device: it joins the workspace and session doc rooms and drives remote
// engines through the durable command queue.

import SwiftUI

@main
struct HarnessApp: App {
    /// APNs registration and notification taps (PushNotifications).
    @UIApplicationDelegateAdaptor(HarnessAppDelegate.self) private var appDelegate
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Perf.shared.startWatching()
        PhoneSplit.migrateStored()
        let model = AppModel()
        _model = State(initialValue: model)
        // A Watch message can launch the app with no window to restore from.
        WatchBridge.shared.attach(model)
        KeyboardDictationCoordinator.shared.startListening()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .harnessAppearance()
                // Monochrome controls: glass buttons, toolbar icons, and
                // toggles render in text color like the desktop — accent
                // stays paint for status/markdown, never chrome.
                .tint(Theme.text)
                .background(Theme.bg)
                .hingeRecede()
                .onAppear {
                    Perf.shared.markFirstFrame()
                    if let scene = UIApplication.shared.connectedScenes
                        .compactMap({ $0 as? UIWindowScene }).first {
                        ThemeStore.shared.attach(to: scene)
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        model.backgrounded()
                        model.flushDocs()
                        PerfSharing.flush()
                    } else if phase == .active {
                        ThemeStore.shared.refreshSystemAppearance()
                        KeyboardSetupMonitor.shared.refresh()
                        KeyboardStatsBackup.shared.autoBackupIfNeeded()
                        if KeyboardSetupMonitor.shared.isKeyboardEnabled {
                            KeyboardSpeechPreparation.shared.prepareIfNeeded()
                        }
                        // Suspension kills sockets without running any
                        // failure path — without this kick the workspace
                        // room stays dead after foregrounding while chat
                        // views reconnect on open (frozen sidebar/Working
                        // indicators against live transcripts, 2026-08-04).
                        model.foregrounded()
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var keyboardCoordinator = KeyboardDictationCoordinator.shared

    var body: some View {
        Group {
            switch model.phase {
            case .signedOut:
                SignInView()
            case .pickingOrg(let tokens, let orgs):
                OrgPickerView(tokens: tokens, orgs: orgs)
            case .ready:
                HomeView()
                    .task {
                        // Sampled, not observed: the snapshots read live
                        // transcripts, so observing them re-rendered the root
                        // on every streamed token. A lock-screen status only
                        // needs a couple of seconds' resolution — and only
                        // while something is running or showing. With every
                        // session quiet there is nothing to sample: wait for
                        // a session row to change instead of waking every 2s.
                        while !Task.isCancelled {
                            model.liveActivities.sync(model.liveActivitySnapshots)
                            if model.liveActivitiesNeedSampling {
                                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
                            } else {
                                await model.untilSessionsChange()
                            }
                        }
                    }
                    // First-run setup after a fresh sign-in (Settings replays it).
                    .fullScreenCover(isPresented: Binding(
                        get: { model.setupPresented },
                        set: { model.setupPresented = $0 }
                    )) {
                        OnboardingView { model.setupPresented = false }
                            .environment(model)
                            .harnessAppearance()
                            .tint(Theme.text)
                    }
            }
        }
        .task { model.restore() }
        .onOpenURL { model.openDeepLink($0) }
        .sheet(item: Bindable(model).pairingReview) { review in
            NavigationStack {
                DirectControlPairingView(review: review)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { model.pairingReview = nil }
                        }
                    }
            }
            .harnessAppearance()
            .tint(Theme.text)
        }
        .sheet(isPresented: Bindable(model).showKeyboardSetup) {
            KeyboardSetupSheet()
                .harnessAppearance()
        }
        .overlay(alignment: .top) {
            if keyboardCoordinator.isForegroundDictating {
                KeyboardDictationBanner(coordinator: keyboardCoordinator)
                    .padding(.top, 54)
                    .padding(.horizontal, 16)
            }
        }
    }
}

private struct KeyboardDictationBanner: View {
    let coordinator: KeyboardDictationCoordinator

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(coordinator.phase == .listening ? Color.red : Theme.accent)
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text("Keyboard Dictation (\(coordinator.activeModelLabel))")
                    .font(Theme.sans(13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(coordinator.statusSubtitle)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.textMuted)
            }
            Spacer()
            Button("Cancel") {
                coordinator.cancelDictation()
            }
            .font(Theme.sans(12, weight: .medium))
            Button("Done") {
                Task { await coordinator.finishDictation() }
            }
            .font(Theme.sans(12, weight: .semibold))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
