import SwiftUI

/// Only the canonical desktop form is accepted. Never decode a host name,
/// network address, or action from a link.
struct DirectControlPairingLink: Hashable {
    let hostId: String
    let pairingId: String

    init?(url: URL) {
        let text = url.absoluteString
        let prefix = "harness://pair?host="
        guard text.utf8.count <= 156, text.hasPrefix(prefix) else { return nil }
        let ids = text.dropFirst(prefix.count).components(separatedBy: "&invite=")
        guard ids.count == 2, ids.allSatisfy(Self.validID) else { return nil }
        hostId = ids[0]
        pairingId = ids[1]
    }

    private static func validID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    func host(in devices: [DeviceRow]) -> DeviceRow? {
        devices.first { $0.canHostSessions && $0.id.utf8.elementsEqual(hostId.utf8) }
    }
}

struct PairingReview: Identifiable {
    let id = UUID()
    let link: DirectControlPairingLink?
}

/// Only the target host can start the invitation or confirm the offered key.
struct DirectControlPairingView: View {
    @Environment(AppModel.self) private var model
    var review: PairingReview? = nil
    @State private var pastedLink: DirectControlPairingLink?
    @State private var invalidPaste = false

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
        if let review {
            if let link = review.link {
                destination(for: link)
            } else {
                ContentUnavailableView("Invalid pairing link", systemImage: "qrcode",
                    description: Text("Scan the code in Settings → Devices on your computer again."))
            }
        } else {
            hostList
        }
    }

    private var hostList: some View {
        List {
            Section {
                PasteButton(payloadType: String.self) { values in
                    guard values.count == 1,
                          let url = URL(string: values[0].trimmingCharacters(in: .whitespacesAndNewlines)),
                          let link = DirectControlPairingLink(url: url) else {
                        invalidPaste = true
                        return
                    }
                    invalidPaste = false
                    pastedLink = link
                }
                .accessibilityLabel("Paste pairing link")
                .accessibilityIdentifier("direct-pair-paste")
                if invalidPaste {
                    Text("Invalid pairing link. Copy a new link from the computer or choose a host below.")
                }
            } header: {
                Text("Pairing link")
            } footer: {
                Text("Scan the QR code with your iPhone camera or paste the link from the computer’s Devices settings.")
            }
            .harnessListRow()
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
        .navigationDestination(item: $pastedLink) { link in destination(for: link) }
    }

    @ViewBuilder
    private func destination(for link: DirectControlPairingLink) -> some View {
        if let host = link.host(in: devices), hostStatus(host.id) != .offline {
            DirectControlOfferView(hostName: host.name, fromLink: true) {
                guard link.host(in: devices) != nil, hostStatus(host.id) != .offline else {
                    throw RelayError.hostOffline
                }
                return try await offer(to: host.id, expectedPairingId: link.pairingId)
            }
            .id(link)
        } else {
            ContentUnavailableView("Computer unavailable", systemImage: "desktopcomputer",
                description: Text("Open CodeGraff on the computer and sign in to the same workspace on both devices. Then scan the code again."))
        }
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

    private func offer(to id: String, expectedPairingId: String? = nil) async throws -> String {
        #if DEBUG
        // Presentation fixture only; never signs a proof or contacts a host.
        if showingFixture {
            if let expectedPairingId, expectedPairingId != "fixture-invitation" {
                throw DirectControlError.replacedInvitation
            }
            return "2673-1f9c-b310"
        }
        #endif
        guard let workspace = model.workspace else { throw RelayError.notConnected }
        return try await workspace.relay(for: id).offerDirectControlPairing(expectedPairingId: expectedPairingId)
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
    var fromLink = false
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
                Section(fromLink ? "Check the computer" : "Start on the host") {
                    if fromLink {
                        Text("Only send an offer if you started pairing on \(hostName). You’ll compare codes before confirming on the computer.")
                    } else {
                        Text("On \(hostName), open Settings → Devices → Pair a device and leave the invitation open.")
                    }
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
