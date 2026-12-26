import SwiftUI

struct DirectControlPairingLink {
    let hostId: String
    let pairingId: String

    init?(url: URL) { return nil }

    func host(in devices: [DeviceRow]) -> DeviceRow? { nil }
}

/// Only the target host can start the invitation or confirm the offered key.
struct DirectControlPairingView: View {
    @Environment(AppModel.self) private var model

    #if DEBUG
    private var showingFixture: Bool {
        model.demo != nil && ProcessInfo.processInfo.arguments.contains("-demo-direct-control-pairing")
    }
    #endif

    private var devices: [DeviceRow] {
        #if DEBUG
        if showingFixture {
            return [DeviceRow(id: "fixture", name: "Field Notes Linux", platform: "linux")]
        }
        #endif
        return model.devices
    }

    var body: some View {
        List {
            Section {
                hosts
            } header: {
                Text("Hosts")
            } footer: {
                Text("Pair this device with the host that runs your sessions. Pairing lets you request approval for direct actions; it does not approve them.")
            }
            .harnessListRow()
        }
        .harnessGroupedList()
        .navigationTitle("Pair a device")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var hosts: some View {
        let candidates = devices.filter(\.canHostSessions)
        if candidates.isEmpty {
            Text("No hosts found. Open CodeGraff on your host and sign in to the same account.")
                .foregroundStyle(Theme.textMuted)
        } else {
            ForEach(candidates) { host in
                let status = hostStatus(host.id)
                NavigationLink {
                    DirectControlOfferView(hostName: host.name) { try await offer(to: host.id) }
                } label: {
                    hostLabel(host.name, status: status)
                }
                .disabled(status == .offline)
                .accessibilityIdentifier("direct-pair-host-\(host.id)")
            }
        }
    }

    private func hostStatus(_ id: String) -> HostStatus {
        #if DEBUG
        if showingFixture { return .online }
        #endif
        return model.hostStatus(id)
    }

    private func offer(to id: String) async throws -> String {
        #if DEBUG
        // Presentation fixture only; never signs a proof or contacts a host.
        if showingFixture { return "2673-1f9c-b310" }
        #endif
        guard let workspace = model.workspace else { throw RelayError.notConnected }
        return try await workspace.relay(for: id).offerDirectControlPairing()
    }

    private func hostLabel(_ name: String, status: HostStatus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
            Text(status == .online ? "Online" : status == .offline ? "Offline" : "Status not confirmed")
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
        }
    }
}

private struct DirectControlOfferView: View {
    let hostName: String
    let offer: @MainActor () async throws -> String
    @State private var request: Task<Void, Never>?
    @State private var code: String?
    @State private var refusal: String?

    var body: some View {
        List {
            if let code {
                Section("Compare codes") {
                    Text(code)
                        .font(.title2.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("direct-pair-code")
                    Text("Confirm on \(hostName) only if it shows this exact code. If it doesn’t match, cancel the invitation on the host.")
                        .accessibilityIdentifier("direct-pair-host-confirmation")
                }
                .harnessListRow()
            } else {
                Section("Start on the host") {
                    Text("On \(hostName), open Settings → Devices → Pair a device and leave the invitation open.")
                    Button {
                        sendOffer()
                    } label: {
                        HStack {
                            Text(request == nil ? "Send pairing offer" : "Sending pairing offer…")
                            if request != nil {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(request != nil)
                    .accessibilityIdentifier("direct-pair-send-offer")
                }
                .harnessListRow()
                if let refusal {
                    Section("Pairing offer failed") {
                        Text(refusal)
                    }
                    .harnessListRow()
                }
            }
        }
        .harnessGroupedList()
        .navigationTitle(hostName)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { request?.cancel() }
    }

    private func sendOffer() {
        guard request == nil else { return }
        refusal = nil
        request = Task { @MainActor in
            defer { request = nil }
            do {
                let comparison = try await offer()
                try Task.checkCancellation()
                code = comparison
            } catch {
                guard !Task.isCancelled else { return }
                refusal = describeUserFacingError(error)
            }
        }
    }
}
