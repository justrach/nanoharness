// Settings > Transcription. Controls the preferred Voice Mode transcription
// backend (on-device Parakeet on a paired Apple Silicon Mac by default, or
// Apple Speech on this iPhone/iPad) and manages the Parakeet model on each Mac.

import SwiftUI

struct VoiceTranscriptionView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(TranscriptionProvider.storageKey) private var providerRaw = TranscriptionProvider.localCohere.rawValue
    @State private var selectedDeviceId: String?
    @State private var state: LoadState = .idle
    @State private var loadedDeviceId: String?
    @State private var onDeviceStatus: HostDictationStatus?
    @State private var busy = false
    @State private var keyboardMonitor = KeyboardSetupMonitor.shared
    @State private var keyboardCoordinator = KeyboardDictationCoordinator.shared
    @State private var showKeyboardSetup = false
    @State private var keepWarm = KeyboardBridge.shared.settings.keepWarmSession

    enum LoadState: Equatable {
        case idle
        case loading
        case loaded(HostDictationStatus)
        case failed(String)
    }

    private var macHosts: [DeviceRow] {
        let candidates = model.devices.filter {
            $0.canHostSessions && ($0.platform == "macos" || $0.platform == "darwin")
        }
        return candidates.filter { model.deviceOnline($0.id) }
            + candidates.filter { !model.deviceOnline($0.id) }
    }

    private var deviceId: String? {
        if let selectedDeviceId, macHosts.contains(where: { $0.id == selectedDeviceId }) {
            return selectedDeviceId
        }
        return macHosts.first?.id
    }

    private var selectedProvider: TranscriptionProvider {
        VoiceTranscriptionRules.resolveProvider(storedRaw: providerRaw)
    }

    private var managedProvider: TranscriptionProvider {
        selectedProvider.isDesktopHost ? selectedProvider : .desktopParakeet
    }

    private var managedModelId: String {
        managedProvider.modelId ?? VoiceTranscriptionRules.modelId
    }

    var body: some View {
        List {
            Section {
                Picker("Provider", selection: Binding(
                    get: { selectedProvider },
                    set: { providerRaw = $0.rawValue }
                )) {
                    Text("Parakeet (Mac)").tag(TranscriptionProvider.desktopParakeet)
                    Text("Cohere Transcribe (Mac)").tag(TranscriptionProvider.desktopCohere)
                    Text("Cohere Transcribe 2.0 · 2B (Mac)").tag(TranscriptionProvider.desktopCohere2B)
                    Text("Cohere Transcribe (On-device)").tag(TranscriptionProvider.localCohere)
                    Text("Cohere Transcribe 2.0 · 2B (On-device)").tag(TranscriptionProvider.localCohere2B)
                    Text("Apple Speech").tag(TranscriptionProvider.appleSpeech)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .accessibilityIdentifier("transcription-provider-picker")
            } header: {
                Text("Transcription")
            } footer: {
                Text("Mac models run on your Apple Silicon Mac over the encrypted relay. Cohere Transcribe (On-device) runs locally on this iPhone using Metal 4 (+ MPP on Apple10+) or Metal 3 with no Mac required. Apple Speech transcribes via iOS Speech.")
            }
            .harnessListRow()

            if selectedProvider.isOnDeviceLocal {
                onDeviceStatusSection
            }

            keyboardSection
            TranslateDictationSection()

            if macHosts.isEmpty {
                if !selectedProvider.isOnDeviceLocal {
                    Section {
                        ContentUnavailableView(
                            "No Mac computers yet",
                            systemImage: "desktopcomputer",
                            description: Text("Open CodeGraff on an Apple Silicon Mac and sign in to download an on-device speech model, or choose Cohere Transcribe (On-device) above.")
                        )
                    }
                    .harnessListRow()
                }
            } else {
                if macHosts.count > 1 {
                    Section {
                        Picker("Mac computer", selection: Binding(
                            get: { deviceId ?? "" },
                            set: { selectedDeviceId = $0 }
                        )) {
                            ForEach(macHosts) { host in
                                Text(model.deviceOnline(host.id) ? host.name : "\(host.name) (offline)")
                                    .tag(host.id)
                            }
                        }
                        .accessibilityIdentifier("transcription-device-picker")
                    }
                    .harnessListRow()
                }
                hostStatusSection
            }
        }
        .harnessGroupedList()
        .refreshable {
            refreshOnDeviceStatus()
            await reload()
        }
        .task(id: "local:\(selectedProvider.rawValue)") { await pollOnDeviceIfDownloading() }
        .task(id: "\(deviceId ?? ""):\(managedModelId)") { await reloadAndPollIfDownloading() }
        .onAppear { keyboardMonitor.refresh() }
        .sheet(isPresented: $showKeyboardSetup) {
            KeyboardSetupSheet()
        }
        .navigationTitle("Transcription")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var keyboardSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("CodeGraff QWERTY + Voice Keyboard")
                        .font(Theme.sans(15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(keyboardStatusLine)
                        .font(Theme.sans(13))
                        .foregroundStyle(Theme.textMuted)
                }
                Spacer()
                Button("Set up") {
                    showKeyboardSetup = true
                }
                .accessibilityIdentifier("keyboard-setup-button")
            }
            .padding(.vertical, 2)

            NavigationLink {
                KeyboardStatsView()
            } label: {
                LabeledContent(
                    "Keyboard Stats & Backup",
                    value: "\(KeyboardStatsStore.shared.snapshot(reloadFromDisk: true).totalWords) words"
                )
            }
            .accessibilityIdentifier("keyboard-stats-link")

            Toggle("Keep background session warm (Cohere)", isOn: Binding(
                get: { keepWarm },
                set: { next in
                    keepWarm = next
                    KeyboardBridge.shared.updateSettings { $0.keepWarmSession = next }
                    if next {
                        Task {
                            await keyboardCoordinator.activateWarmSession()
                            keyboardMonitor.refresh()
                        }
                    } else {
                        keyboardCoordinator.deactivateWarmSession()
                        keyboardMonitor.refresh()
                    }
                }
            ))
            .accessibilityIdentifier("keyboard-warm-session-toggle")
        } header: {
            Text("System Keyboard")
        } footer: {
            Text("Use the CodeGraff keyboard in any iOS app for full QWERTY typing plus one-tap on-device voice dictation and translation.")
        }
        .harnessListRow()
    }

    private var keyboardStatusLine: String {
        if !keyboardMonitor.isKeyboardEnabled {
            return "Not enabled in iOS Settings yet"
        }
        if !keyboardMonitor.hasObservedFullAccess {
            return "Enabled · Enable Allow Full Access for voice"
        }
        if keyboardMonitor.isWarmSessionActive {
            return "Ready · Warm Cohere session active"
        }
        return "Ready · In-keyboard speech active"
    }

    @ViewBuilder
    private var onDeviceStatusSection: some View {
        let activeProvider = selectedProvider
        if let modelId = activeProvider.modelId {
            let current = onDeviceStatus?.modelId == modelId
                ? onDeviceStatus!
                : OnDeviceCohereManager.shared.dictationStatus(modelId: modelId)
            let action = VoiceTranscriptionRules.hostAction(status: current)
            let totalBytes = current.totalBytes > 0 ? current.totalBytes : activeProvider.defaultBytes
            let sizeLabel = VoiceTranscriptionRules.formatBytes(totalBytes)
            let fallbackTitle = activeProvider == .localCohere2B
                ? VoiceTranscriptionRules.cohere2BModelTitle
                : VoiceTranscriptionRules.cohereModelTitle

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(current.title ?? fallbackTitle)
                        .font(Theme.sans(15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(OnDeviceCohereManager.shared.hardwareSummary)
                        .font(Theme.sans(12, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("ondevice-metal-summary")
                    Text(onDeviceStatusSummary(status: current, action: action, totalBytes: totalBytes))
                        .font(Theme.sans(13))
                        .foregroundStyle(Theme.textMuted)
                    if action == .waitDownload {
                        ProgressView(value: Double(current.partBytes), total: Double(max(totalBytes, 1)))
                            .padding(.top, 4)
                    }
                    if let failure = current.failure, !failure.isEmpty {
                        Text(failure)
                            .font(Theme.sans(12))
                            .foregroundStyle(Theme.danger)
                            .padding(.top, 2)
                    }
                }
                .padding(.vertical, 4)

                switch action {
                case .listen:
                    Button("Remove model", role: .destructive) {
                        Task {
                            busy = true
                            defer { busy = false }
                            onDeviceStatus = await OnDeviceCohereManager.shared.removeDictationModel(modelId: modelId)
                        }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("ondevice-remove-model")

                case .waitDownload:
                    Button("Cancel download", role: .destructive) {
                        Task {
                            busy = true
                            defer { busy = false }
                            onDeviceStatus = await OnDeviceCohereManager.shared.cancelDictationDownload(modelId: modelId)
                        }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("ondevice-cancel-download")

                case .needsDownload:
                    Button(current.phase == "paused" && current.partBytes > 0
                        ? "Resume download"
                        : "Download on this device (\(sizeLabel))") {
                        Task {
                            busy = true
                            defer { busy = false }
                            do {
                                onDeviceStatus = try await OnDeviceCohereManager.shared.downloadDictationModel(modelId: modelId)
                            } catch {
                                var updated = OnDeviceCohereManager.shared.dictationStatus(modelId: modelId)
                                updated.failure = describeUserFacingError(error)
                                onDeviceStatus = updated
                            }
                            await pollOnDeviceIfDownloading()
                        }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("ondevice-download-model")

                    if current.partBytes > 0 {
                        Button("Remove partial download", role: .destructive) {
                            Task {
                                busy = true
                                defer { busy = false }
                                onDeviceStatus = await OnDeviceCohereManager.shared.removeDictationModel(modelId: modelId)
                            }
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("ondevice-remove-partial")
                    }

                case .unsupported:
                    EmptyView()
                }
            } header: {
                Text("On-device model on this iPhone")
            } footer: {
                let footerText = activeProvider == .localCohere2B
                    ? "Cohere Transcribe 2.0 (2B, 14 languages, Q8_0, Apache-2.0) runs locally via Metal on-device (Metal 4 queue + low-memory Q8 encoder on 8 GB iPhones, Metal 4 + MPP on higher-memory devices)."
                    : "Cohere Transcribe 2.0 Nano (14 languages, Q8_0, Apache-2.0) runs locally via Metal on-device (Metal 4 + MPP on Apple10+ devices, Metal 3 on Simulator & older GPUs)."
                Text(footerText)
            }
            .harnessListRow()
        }
    }

    private func onDeviceStatusSummary(status: HostDictationStatus, action: HostDictationAction, totalBytes: UInt64) -> String {
        switch action {
        case .unsupported:
            return "Metal GPU support is unavailable on this device."
        case .listen:
            return "Ready on this device"
        case .waitDownload:
            return "Downloading… \(VoiceTranscriptionRules.formatProgress(partBytes: status.partBytes, totalBytes: totalBytes))"
        case .needsDownload:
            if status.phase == "paused" && status.partBytes > 0 {
                return "Paused at \(VoiceTranscriptionRules.formatProgress(partBytes: status.partBytes, totalBytes: totalBytes))"
            }
            return "Not downloaded (\(VoiceTranscriptionRules.formatBytes(totalBytes)))"
        }
    }

    private func refreshOnDeviceStatus() {
        guard selectedProvider.isOnDeviceLocal, let modelId = selectedProvider.modelId else { return }
        onDeviceStatus = OnDeviceCohereManager.shared.dictationStatus(modelId: modelId)
    }

    private func pollOnDeviceIfDownloading() async {
        refreshOnDeviceStatus()
        guard selectedProvider.isOnDeviceLocal, let modelId = selectedProvider.modelId else { return }
        while !Task.isCancelled,
              selectedProvider.isOnDeviceLocal,
              selectedProvider.modelId == modelId,
              let status = onDeviceStatus,
              VoiceTranscriptionRules.hostAction(status: status) == .waitDownload {
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled else { return }
            onDeviceStatus = OnDeviceCohereManager.shared.dictationStatus(modelId: modelId)
        }
    }

    @ViewBuilder
    private var hostStatusSection: some View {
        let hostName = deviceId.map { model.deviceName($0) } ?? "Mac"
        switch state {
        case .idle, .loading:
            Section {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
            .harnessListRow()

        case .failed(let message):
            Section {
                Text(message)
                    .foregroundStyle(Theme.textMuted)
                Button("Retry") {
                    Task { await reloadAndPollIfDownloading() }
                }
                .accessibilityIdentifier("transcription-retry")
            }
            .harnessListRow()

        case .loaded(let status):
            let activeProvider = managedProvider
            let activeModelId = managedModelId
            let action = VoiceTranscriptionRules.hostAction(status: status)
            let fallbackBytes = activeProvider.defaultBytes > 0 ? activeProvider.defaultBytes : VoiceTranscriptionRules.modelBytes
            let totalBytes = status.totalBytes > 0 ? status.totalBytes : fallbackBytes
            let sizeLabel = VoiceTranscriptionRules.formatBytes(totalBytes)
            let fallbackTitle: String = switch activeProvider {
            case .desktopCohere: VoiceTranscriptionRules.cohereModelTitle
            case .desktopCohere2B: VoiceTranscriptionRules.cohere2BModelTitle
            default: VoiceTranscriptionRules.modelTitle
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.title ?? fallbackTitle)
                        .font(Theme.sans(15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(statusSummary(status: status, action: action, hostName: hostName, provider: activeProvider))
                        .font(Theme.sans(13))
                        .foregroundStyle(Theme.textMuted)
                    if action == .waitDownload {
                        ProgressView(value: Double(status.partBytes), total: Double(max(totalBytes, 1)))
                            .padding(.top, 4)
                    }
                    if let failure = status.failure, !failure.isEmpty {
                        Text(failure)
                            .font(Theme.sans(12))
                            .foregroundStyle(Theme.danger)
                            .padding(.top, 2)
                    }
                }
                .padding(.vertical, 4)

                switch action {
                case .listen:
                    Button("Remove model", role: .destructive) {
                        Task { await runAction { try await model.removeDictationModel(deviceId: $0, modelId: activeModelId) } }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("transcription-remove-model")

                case .waitDownload:
                    Button("Cancel download", role: .destructive) {
                        Task { await runAction { try await model.cancelDictationDownload(deviceId: $0, modelId: activeModelId) } }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("transcription-cancel-download")

                case .needsDownload:
                    Button(status.phase == "paused" && status.partBytes > 0
                        ? "Resume download"
                        : "Download on \(hostName) (\(sizeLabel))") {
                        Task {
                            await runAction { try await model.downloadDictationModel(deviceId: $0, modelId: activeModelId) }
                            await reloadAndPollIfDownloading()
                        }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("transcription-download-model")

                    if status.partBytes > 0 {
                        Button("Remove partial download", role: .destructive) {
                            Task { await runAction { try await model.removeDictationModel(deviceId: $0, modelId: activeModelId) } }
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("transcription-remove-partial")
                    }

                case .unsupported:
                    EmptyView()
                }
            } header: {
                Text("On-device model on \(hostName)")
            } footer: {
                let footerText: String = switch activeProvider {
                case .desktopCohere:
                    "Cohere Transcribe 2.0 Nano (14 languages, Q8_0, Apache-2.0) runs locally in CodeGraff on Apple Silicon Macs."
                case .desktopCohere2B:
                    "Cohere Transcribe 2.0 (2B, 14 languages, Q8_0, Apache-2.0) runs locally in CodeGraff on Apple Silicon Macs."
                default:
                    "Parakeet Unified English 0.6B (NVIDIA Open Model License) runs locally in CodeGraff on Apple Silicon Macs."
                }
                Text(footerText)
            }
            .harnessListRow()
        }
    }

    private func statusSummary(status: HostDictationStatus, action: HostDictationAction, hostName: String, provider: TranscriptionProvider) -> String {
        let fallbackBytes = provider.defaultBytes > 0 ? provider.defaultBytes : VoiceTranscriptionRules.modelBytes
        let total = status.totalBytes > 0 ? status.totalBytes : fallbackBytes
        switch action {
        case .unsupported:
            if !status.platformSupported {
                return "\(hostName) is not an Apple Silicon Mac."
            }
            return "Update CodeGraff on \(hostName) to enable the speech worker."
        case .listen:
            return "Ready on \(hostName)"
        case .waitDownload:
            if status.phase == "converting" || status.phase == "installing" {
                return "Preparing model on \(hostName)…"
            }
            return "Downloading… \(VoiceTranscriptionRules.formatProgress(partBytes: status.partBytes, totalBytes: total))"
        case .needsDownload:
            if status.phase == "paused" && status.partBytes > 0 {
                return "Paused at \(VoiceTranscriptionRules.formatProgress(partBytes: status.partBytes, totalBytes: total))"
            }
            return "Not downloaded (\(VoiceTranscriptionRules.formatBytes(total)))"
        }
    }

    private func reload() async {
        guard let deviceId else { return }
        let requestedModelId = managedModelId
        if case .loaded = state, loadedDeviceId == deviceId {} else { state = .loading }
        let name = model.deviceName(deviceId)
        do {
            let status = try await model.dictationStatus(deviceId: deviceId, modelId: requestedModelId)
            guard self.deviceId == deviceId, self.managedModelId == requestedModelId else { return }
            loadedDeviceId = deviceId
            state = .loaded(status)
        } catch {
            guard self.deviceId == deviceId, self.managedModelId == requestedModelId else { return }
            state = .failed(VoiceTranscriptionRules.failureMessage(error, deviceName: name, provider: managedProvider))
        }
    }

    private func reloadAndPollIfDownloading() async {
        await reload()
        while !Task.isCancelled,
              let currentId = deviceId,
              case .loaded(let status) = state,
              VoiceTranscriptionRules.hostAction(status: status) == .waitDownload {
            let requestedModelId = managedModelId
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, self.deviceId == currentId, self.managedModelId == requestedModelId else { return }
            let name = model.deviceName(currentId)
            do {
                let refreshed = try await model.dictationStatus(deviceId: currentId, modelId: requestedModelId)
                guard self.deviceId == currentId, self.managedModelId == requestedModelId else { return }
                loadedDeviceId = currentId
                state = .loaded(refreshed)
            } catch {
                guard self.deviceId == currentId, self.managedModelId == requestedModelId else { return }
                state = .failed(VoiceTranscriptionRules.failureMessage(error, deviceName: name, provider: managedProvider))
                return
            }
        }
    }

    private func runAction(_ op: (String) async throws -> HostDictationStatus) async {
        guard let deviceId, !busy else { return }
        busy = true
        defer { busy = false }
        let name = model.deviceName(deviceId)
        let activeProvider = managedProvider
        let activeModel = managedModelId
        do {
            let updated = try await op(deviceId)
            guard self.deviceId == deviceId, self.managedModelId == activeModel else { return }
            loadedDeviceId = deviceId
            state = .loaded(updated)
        } catch {
            guard self.deviceId == deviceId, self.managedModelId == activeModel else { return }
            state = .failed(VoiceTranscriptionRules.failureMessage(error, deviceName: name, provider: activeProvider))
        }
    }
}
