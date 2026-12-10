import SwiftUI

struct VoiceSessionSheet: View {
    let store: SessionStore
    let chat: Chat
    let runLive: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model: AppModel?
    @State private var manager: SessionVoiceManager

    init(store: SessionStore, chat: Chat, runLive: Bool) {
        self.store = store
        self.chat = chat
        self.runLive = runLive
        let isDemo = ProcessInfo.processInfo.arguments.contains("-demo")
        _manager = State(initialValue: SessionVoiceManager(chatId: chat.id, demoMode: isDemo))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    Text(chat.displayTitle)
                        .font(Theme.sans(17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(statusTitle)
                        .font(Theme.sans(13, weight: .medium))
                        .foregroundStyle(orbTint)
                        .accessibilityIdentifier("voice-session-status")
                    providerMenu
                }
                .padding(.top, 12)

                Spacer(minLength: 8)

                VoiceOrbView(phase: manager.phase, level: manager.audioLevel, tint: orbTint)
                    .frame(width: 152, height: 152)
                    .accessibilityIdentifier("voice-session-orb")

                transcriptCard
                    .padding(.horizontal, 24)

                if let notice = manager.notice, !notice.isEmpty {
                    Text(notice)
                        .font(Theme.sans(13, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .accessibilityIdentifier("voice-notice")
                }

                phaseActionControls
                    .padding(.horizontal, 24)

                Spacer(minLength: 8)

                controlBar
                    .padding(.bottom, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        manager.autoSpeakReplies.toggle()
                    } label: {
                        Image(systemName: manager.autoSpeakReplies ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .foregroundStyle(manager.autoSpeakReplies ? Theme.text : Theme.textMuted)
                    }
                    .accessibilityLabel(manager.autoSpeakReplies ? "Spoken replies on" : "Spoken replies off")
                    .accessibilityIdentifier("voice-toggle-tts")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        manager.stop()
                        dismiss()
                    }
                    .accessibilityIdentifier("voice-done")
                }
            }
        }
        .presentationDetents([.fraction(0.68), .large])
        .presentationDragIndicator(.visible)
        .task {
            if let model {
                manager.configureHost(
                    transport: model,
                    chatHostId: chat.deviceId,
                    devices: model.devices,
                    deviceOnline: { model.deviceOnline($0) }
                )
            }
            await manager.start(entries: store.entries, runLive: runLive) { prompt in
                VoicePrompt.send(prompt, store: store, chat: chat, manager: manager)
            }
        }
        .onChange(of: store.revision) { _, _ in
            manager.observeSession(entries: store.entries, runLive: runLive)
        }
        .onChange(of: runLive) { _, live in
            manager.observeSession(entries: store.entries, runLive: live)
        }
        .onDisappear {
            manager.stop()
        }
    }

    private var providerChipLabel: String {
        switch manager.provider {
        case .desktopParakeet:
            if let host = manager.activeHostName, !host.isEmpty {
                return "Parakeet · \(host)"
            }
            return "Parakeet (Mac)"
        case .desktopCohere:
            if let host = manager.activeHostName, !host.isEmpty {
                return "Cohere · \(host)"
            }
            return "Cohere Transcribe (Mac)"
        case .desktopCohere2B:
            if let host = manager.activeHostName, !host.isEmpty {
                return "Cohere 2B · \(host)"
            }
            return "Cohere 2.0 · 2B (Mac)"
        case .localCohere:
            if let backend = manager.activeBackendSummary, !backend.isEmpty {
                return "Cohere · \(backend)"
            }
            return "Cohere (On-device)"
        case .localCohere2B:
            if let backend = manager.activeBackendSummary, !backend.isEmpty {
                return "Cohere 2B · \(backend)"
            }
            return "Cohere 2B (On-device)"
        case .appleSpeech:
            return "Apple Speech"
        }
    }

    private var providerMenu: some View {
        Menu {
            Button {
                Task { await manager.switchProvider(.desktopParakeet) }
            } label: {
                Label(
                    manager.activeHostName.map { "Parakeet · \($0)" } ?? "Parakeet (Mac)",
                    systemImage: manager.provider == .desktopParakeet ? "checkmark" : "waveform"
                )
            }
            .accessibilityIdentifier("voice-provider-parakeet")

            Button {
                Task { await manager.switchProvider(.desktopCohere) }
            } label: {
                Label(
                    manager.activeHostName.map { "Cohere · \($0)" } ?? "Cohere Transcribe (Mac)",
                    systemImage: manager.provider == .desktopCohere ? "checkmark" : "globe"
                )
            }
            .accessibilityIdentifier("voice-provider-cohere")

            Button {
                Task { await manager.switchProvider(.desktopCohere2B) }
            } label: {
                Label(
                    manager.activeHostName.map { "Cohere 2B · \($0)" } ?? "Cohere Transcribe 2.0 · 2B (Mac)",
                    systemImage: manager.provider == .desktopCohere2B ? "checkmark" : "globe"
                )
            }
            .accessibilityIdentifier("voice-provider-cohere-2b")

            Button {
                Task { await manager.switchProvider(.localCohere) }
            } label: {
                Label(
                    "Cohere (On-device)",
                    systemImage: manager.provider == .localCohere ? "checkmark" : "iphone"
                )
            }
            .accessibilityIdentifier("voice-provider-cohere-local")

            Button {
                Task { await manager.switchProvider(.localCohere2B) }
            } label: {
                Label(
                    "Cohere 2B (On-device)",
                    systemImage: manager.provider == .localCohere2B ? "checkmark" : "iphone"
                )
            }
            .accessibilityIdentifier("voice-provider-cohere-2b-local")

            Button {
                Task { await manager.switchProvider(.appleSpeech) }
            } label: {
                Label(
                    "Apple Speech",
                    systemImage: manager.provider == .appleSpeech ? "checkmark" : "mic"
                )
            }
            .accessibilityIdentifier("voice-provider-apple")
        } label: {
            HStack(spacing: 4) {
                Text(providerChipLabel)
                    .font(Theme.sans(12, weight: .medium))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(Theme.textMuted)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.text.opacity(0.06), in: Capsule())
        }
        .accessibilityIdentifier("voice-provider-picker")
    }

    @ViewBuilder
    private var phaseActionControls: some View {
        switch manager.phase {
        case .needsDownload(let hostId, let hostName, let totalBytes):
            let sizeLabel = VoiceTranscriptionRules.formatBytes(totalBytes)
            let downloadLabel = hostId == SessionVoiceManager.localDeviceHostId
                ? "Download on this device (\(sizeLabel))"
                : "Download on \(hostName) (\(sizeLabel))"
            VStack(spacing: 10) {
                Button {
                    Task { await manager.downloadModelOnHost() }
                } label: {
                    Text(downloadLabel)
                        .font(Theme.sans(14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(manager.isStartingDownload)
                .accessibilityIdentifier("voice-download-model")

                Button {
                    Task { await manager.switchProvider(.appleSpeech) }
                } label: {
                    Text("Use Apple Speech")
                        .font(Theme.sans(13, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                }
                .accessibilityIdentifier("voice-use-apple-speech")
            }

        case .downloading(_, _, let partBytes, let totalBytes):
            let total = max(totalBytes, 1)
            VStack(spacing: 10) {
                ProgressView(value: Double(partBytes), total: Double(total))
                    .tint(orbTint)
                Text(VoiceTranscriptionRules.formatProgress(partBytes: partBytes, totalBytes: total))
                    .font(Theme.sans(12, weight: .medium))
                    .foregroundStyle(Theme.textMuted)
                    .monospacedDigit()
                Button("Cancel", role: .destructive) {
                    Task { await manager.cancelHostDownload() }
                }
                .font(Theme.sans(13, weight: .semibold))
                .accessibilityIdentifier("voice-cancel-download")
            }

        case .error:
            HStack(spacing: 12) {
                Button {
                    Task {
                        if let model {
                            manager.configureHost(
                                transport: model,
                                chatHostId: chat.deviceId,
                                devices: model.devices,
                                deviceOnline: { model.deviceOnline($0) }
                            )
                        }
                        await manager.start(entries: store.entries, runLive: runLive) { prompt in
                            VoicePrompt.send(prompt, store: store, chat: chat, manager: manager)
                        }
                    }
                } label: {
                    Text("Retry")
                        .font(Theme.sans(14, weight: .semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .accessibilityIdentifier("voice-retry")

                if manager.provider != .appleSpeech {
                    Button {
                        Task { await manager.switchProvider(.appleSpeech) }
                    } label: {
                        Text("Use Apple Speech")
                            .font(Theme.sans(14, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("voice-use-apple-speech")
                }
            }

        default:
            EmptyView()
        }
    }

    private var statusTitle: String {
        switch manager.phase {
        case .idle, .requestingPermission: return "Starting Voice Mode…"
        case .needsDownload(let hostId, let hostName, _):
            return hostId == SessionVoiceManager.localDeviceHostId
                ? manager.provider.shortName
                : "\(manager.provider.shortName) on \(hostName)"
        case .downloading(let hostId, let hostName, _, _):
            return hostId == SessionVoiceManager.localDeviceHostId
                ? "Downloading on this device…"
                : "Downloading on \(hostName)…"
        case .listening: return runLive ? "Agent working · Listening" : "Listening…"
        case .transcribing: return "Transcribing…"
        case .processing: return "Thinking…"
        case .speaking: return "Speaking…"
        case .muted: return "Microphone muted"
        case .error: return "Voice unavailable"
        }
    }

    private var orbTint: Color {
        switch manager.phase {
        case .listening:
            return Color(red: 0.16, green: 0.72, blue: 0.52)
        case .transcribing, .processing:
            return Color(red: 0.90, green: 0.38, blue: 0.64)
        case .speaking, .downloading:
            return Color(red: 0.25, green: 0.56, blue: 0.94)
        case .muted, .idle, .requestingPermission, .needsDownload:
            return Theme.textMuted
        case .error:
            return Theme.danger
        }
    }

    @ViewBuilder
    private var transcriptCard: some View {
        let content: String = {
            switch manager.phase {
            case .listening(let text):
                if !text.isEmpty { return text }
                return manager.provider.isDesktopHost
                    ? "Speak naturally — tap Send now or pause to transcribe on your Mac."
                    : "Speak naturally — pauses send your turn automatically."
            case .transcribing:
                if let host = manager.activeHostName, !host.isEmpty {
                    return "Transcribing on \(host)…"
                }
                return "Transcribing…"
            case .needsDownload(_, let hostName, _):
                return "\(manager.provider.shortName) speech model isn't downloaded on \(hostName) yet."
            case .downloading(_, let hostName, let part, let total):
                return "Downloading on \(hostName)… \(part / 1_000_000) of \(max(total, 1) / 1_000_000) MB"
            case .processing(let prompt):
                return prompt
            case .speaking(let reply):
                return reply
            case .muted:
                return "Tap Unmute when you're ready to talk again."
            case .error(let message):
                return message
            case .idle, .requestingPermission:
                return "Preparing audio session…"
            }
        }()

        ScrollView {
            Text(content)
                .font(Theme.sans(15))
                .foregroundStyle(manager.currentTranscript == nil ? Theme.textMuted : Theme.text)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
        }
        .frame(minHeight: 58, maxHeight: 110)
        .background(Theme.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("voice-transcript-card")
    }

    private var controlBar: some View {
        let isMuted: Bool = {
            if case .muted = manager.phase { return true }
            return false
        }()
        let canSendNow: Bool = {
            if case .listening(let text) = manager.phase {
                if manager.provider.isDesktopHost { return true }
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return false
        }()
        let isSpeaking: Bool = {
            if case .speaking = manager.phase { return true }
            return false
        }()

        return HStack(spacing: 24) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                manager.toggleMute()
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(isMuted ? Theme.onAccent : Theme.text)
                        .frame(width: 56, height: 56)
                        .background(isMuted ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.surface), in: Circle())
                    Text(isMuted ? "Unmute" : "Mute")
                        .font(Theme.sans(12, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("voice-mute-button")

            if isSpeaking {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    manager.interruptSpeech()
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 56, height: 56)
                            .background(orbTint, in: Circle())
                        Text("Interrupt")
                            .font(Theme.sans(12, weight: .medium))
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("voice-interrupt-button")
            } else if canSendNow {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    manager.sendCurrentTranscriptNow()
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 56, height: 56)
                            .background(Theme.accent, in: Circle())
                        Text("Send now")
                            .font(Theme.sans(12, weight: .medium))
                            .foregroundStyle(Theme.textMuted)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("voice-send-now")
            }

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                manager.stop()
                dismiss()
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: "xmark")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(Theme.danger, in: Circle())
                    Text("End")
                        .font(Theme.sans(12, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("voice-end-button")
        }
    }
}

private struct VoiceOrbView: View {
    let phase: SessionVoiceRules.Phase
    let level: Double
    let tint: Color

    var body: some View {
        let clamped = min(max(level, 0.08), 1.0)
        ZStack {
            Circle()
                .fill(tint.opacity(0.12))
                .scaleEffect(0.88 + clamped * 0.24)
            Circle()
                .strokeBorder(tint.opacity(0.28), lineWidth: 2)
                .scaleEffect(0.72 + clamped * 0.16)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [tint.opacity(0.95), tint.opacity(0.55)],
                        center: .topLeading,
                        startRadius: 8,
                        endRadius: 80
                    )
                )
                .frame(width: 90, height: 90)
                .shadow(color: tint.opacity(0.35), radius: 18, y: 6)
            Image(systemName: centerSymbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white)
        }
        .animation(.easeOut(duration: 0.18), value: clamped)
    }

    private var centerSymbol: String {
        switch phase {
        case .listening: return "waveform"
        case .transcribing, .processing: return "Sparkles".lowercased() == "sparkles" ? "ellipsis" : "waveform"
        case .speaking: return "speaker.wave.2.fill"
        case .downloading: return "arrow.down.circle.fill"
        case .needsDownload: return "arrow.down.circle"
        case .muted: return "mic.slash.fill"
        case .error: return "exclamationmark.triangle.fill"
        case .idle, .requestingPermission: return "waveform"
        }
    }
}

/// Voice Mode's send. A prompt the store refuses (the host's remote control is
/// off, #379) ends the take with the reason instead of waiting for a reply
/// that will never come.
enum VoicePrompt {
    @MainActor
    static func send(_ prompt: String, store: SessionStore, chat: Chat, manager: SessionVoiceManager) {
        guard !store.sendRun(prompt: prompt, chat: chat) else { return }
        manager.promptRefused(store.remoteControlGate.refusal
            ?? "This prompt wasn't sent. Close Voice Mode and try again from the composer.")
    }
}
