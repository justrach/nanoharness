// Settings > Transcription. Controls the preferred Voice Mode transcription
// backend (on-device Parakeet on a paired Apple Silicon Mac by default, or
// Apple Speech on this iPhone/iPad) and manages the Parakeet model on each Mac.

import SwiftUI

struct VoiceTranscriptionView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(TranscriptionProvider.storageKey) private var providerRaw = TranscriptionProvider.desktopParakeet.rawValue
    @State private var selectedDeviceId: String?
    @State private var state: LoadState = .idle
    @State private var loadedDeviceId: String?
    @State private var busy = false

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

    var body: some View {
        List {
            Section {
                Picker("Provider", selection: Binding(
                    get: { selectedProvider },
                    set: { providerRaw = $0.rawValue }
                )) {
                    Text("Parakeet (Mac)").tag(TranscriptionProvider.desktopParakeet)
                    Text("Apple Speech").tag(TranscriptionProvider.appleSpeech)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .accessibilityIdentifier("transcription-provider-picker")
            } header: {
                Text("Transcription")
            } footer: {
                Text("Parakeet runs privately on your Apple Silicon Mac over the encrypted relay when Voice Mode is active. Apple Speech transcribes directly on this device.")
            }
            .harnessListRow()

            if macHosts.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Mac computers yet",
                        systemImage: "desktopcomputer",
                        description: Text("Open Harness on an Apple Silicon Mac and sign in to download Parakeet.")
                    )
                }
                .harnessListRow()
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
        .refreshable { await reload() }
        .task(id: deviceId) { await reloadAndPollIfDownloading() }
        .navigationTitle("Transcription")
        .navigationBarTitleDisplayMode(.inline)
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
            let action = VoiceTranscriptionRules.hostAction(status: status)
            let totalBytes = status.totalBytes > 0 ? status.totalBytes : VoiceTranscriptionRules.modelBytes
            let mb = max(totalBytes, 1) / 1_000_000
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.title ?? VoiceTranscriptionRules.modelTitle)
                        .font(Theme.sans(15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(statusSummary(status: status, action: action, hostName: hostName))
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
                        Task { await runAction { try await model.removeDictationModel(deviceId: $0) } }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("transcription-remove-model")

                case .waitDownload:
                    Button("Cancel download", role: .destructive) {
                        Task { await runAction { try await model.cancelDictationDownload(deviceId: $0) } }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("transcription-cancel-download")

                case .needsDownload:
                    Button(status.phase == "paused" && status.partBytes > 0
                        ? "Resume download"
                        : "Download on \(hostName) (\(mb) MB)") {
                        Task {
                            await runAction { try await model.downloadDictationModel(deviceId: $0) }
                            await reloadAndPollIfDownloading()
                        }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("transcription-download-model")

                    if status.partBytes > 0 {
                        Button("Remove partial download", role: .destructive) {
                            Task { await runAction { try await model.removeDictationModel(deviceId: $0) } }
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
                Text("Parakeet Unified English 0.6B (CC-BY-4.0) runs locally in Harness on Apple Silicon Macs.")
            }
            .harnessListRow()
        }
    }

    private func statusSummary(status: HostDictationStatus, action: HostDictationAction, hostName: String) -> String {
        let total = max(status.totalBytes, 1)
        switch action {
        case .unsupported:
            if !status.platformSupported {
                return "\(hostName) is not an Apple Silicon Mac."
            }
            return "Update Harness on \(hostName) to enable the Parakeet worker."
        case .listen:
            return "Ready on \(hostName)"
        case .waitDownload:
            if status.phase == "converting" || status.phase == "installing" {
                return "Preparing model on \(hostName)…"
            }
            return "Downloading… \(status.partBytes / 1_000_000) of \(total / 1_000_000) MB"
        case .needsDownload:
            if status.phase == "paused" && status.partBytes > 0 {
                return "Paused at \(status.partBytes / 1_000_000) of \(total / 1_000_000) MB"
            }
            return "Not downloaded (\(total / 1_000_000) MB)"
        }
    }

    private func reload() async {
        guard let deviceId else { return }
        if case .loaded = state, loadedDeviceId == deviceId {} else { state = .loading }
        let name = model.deviceName(deviceId)
        do {
            let status = try await model.dictationStatus(deviceId: deviceId)
            guard self.deviceId == deviceId else { return }
            loadedDeviceId = deviceId
            state = .loaded(status)
        } catch {
            guard self.deviceId == deviceId else { return }
            state = .failed(VoiceTranscriptionRules.failureMessage(error, deviceName: name))
        }
    }

    private func reloadAndPollIfDownloading() async {
        await reload()
        while !Task.isCancelled,
              let currentId = deviceId,
              case .loaded(let status) = state,
              VoiceTranscriptionRules.hostAction(status: status) == .waitDownload {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, self.deviceId == currentId else { return }
            let name = model.deviceName(currentId)
            do {
                let refreshed = try await model.dictationStatus(deviceId: currentId)
                guard self.deviceId == currentId else { return }
                loadedDeviceId = currentId
                state = .loaded(refreshed)
            } catch {
                guard self.deviceId == currentId else { return }
                state = .failed(VoiceTranscriptionRules.failureMessage(error, deviceName: name))
                return
            }
        }
    }

    private func runAction(_ op: (String) async throws -> HostDictationStatus) async {
        guard let deviceId, !busy else { return }
        busy = true
        defer { busy = false }
        let name = model.deviceName(deviceId)
        do {
            let updated = try await op(deviceId)
            guard self.deviceId == deviceId else { return }
            loadedDeviceId = deviceId
            state = .loaded(updated)
        } catch {
            guard self.deviceId == deviceId else { return }
            state = .failed(VoiceTranscriptionRules.failureMessage(error, deviceName: name))
        }
    }
}
