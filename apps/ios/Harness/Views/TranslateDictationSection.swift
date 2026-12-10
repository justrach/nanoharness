import SwiftUI
#if canImport(Translation)
import Translation
#endif

struct TranslateDictationSection: View {
    @State private var settings = KeyboardBridge.shared.settings
    @State private var packStatus: DictationTranslation.PackStatus = .sameLanguage
    @State private var historyCount = KeyboardBridge.shared.history.count
    @State private var isPreparingPack = false

    #if canImport(Translation)
    @State private var downloadConfig: TranslationSession.Configuration?
    #endif

    var body: some View {
        Group {
            Section {
                Toggle("Translate what I say", isOn: Binding(
                    get: { settings.translateEnabled },
                    set: { next in
                        KeyboardBridge.shared.updateSettings { $0.translateEnabled = next }
                        settings = KeyboardBridge.shared.settings
                    }
                ))
                .accessibilityIdentifier("dictation-translate-toggle")

                Picker("Target language", selection: Binding(
                    get: { settings.translateTargetCode },
                    set: { next in
                        KeyboardBridge.shared.updateSettings { $0.translateTargetCode = next }
                        settings = KeyboardBridge.shared.settings
                    }
                )) {
                    ForEach(TranslationTarget.all) { tgt in
                        Text("\(tgt.label) (\(tgt.shortCode))").tag(tgt.code)
                    }
                }
                .accessibilityIdentifier("dictation-translate-target-picker")

                packStatusRow
            } header: {
                Text("Speak-to-Translate (On-device)")
            } footer: {
                Text("Dictate in any spoken language and automatically insert the translated text using Apple's on-device Translation models.")
            }
            .harnessListRow()
            .modifier(TranslationDownloadModifier(downloadConfig: $downloadConfig) {
                isPreparingPack = false
                await refreshPackStatus()
            })

            Section {
                Toggle("Strip trailing period", isOn: Binding(
                    get: { settings.stripFinalPeriod },
                    set: { next in
                        KeyboardBridge.shared.updateSettings { $0.stripFinalPeriod = next }
                        settings = KeyboardBridge.shared.settings
                    }
                ))

                Toggle("Lowercase output", isOn: Binding(
                    get: { settings.lowercase },
                    set: { next in
                        KeyboardBridge.shared.updateSettings { $0.lowercase = next }
                        settings = KeyboardBridge.shared.settings
                    }
                ))

                VStack(alignment: .leading, spacing: 6) {
                    Text("Word replacements (heard => written)")
                        .font(Theme.sans(13, weight: .medium))
                        .foregroundStyle(Theme.textMuted)
                    TextField(
                        "nano ui => nanoui; um => ",
                        text: Binding(
                            get: { settings.replacements },
                            set: { next in
                                KeyboardBridge.shared.updateSettings { $0.replacements = next }
                                settings = KeyboardBridge.shared.settings
                            }
                        ),
                        axis: .vertical
                    )
                    .lineLimit(2...5)
                    .font(Theme.mono(13))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
                .padding(.vertical, 4)

                if historyCount > 0 {
                    Button("Clear keyboard dictation history (\(historyCount))", role: .destructive) {
                        KeyboardBridge.shared.clearHistory()
                        historyCount = 0
                    }
                }
            } header: {
                Text("Output & Replacements")
            }
            .harnessListRow()
        }
        .task(id: settings.translateTargetCode) {
            await refreshPackStatus()
            historyCount = KeyboardBridge.shared.history.count
        }
    }

    @ViewBuilder
    private var packStatusRow: some View {
        let target = TranslationTarget.find(code: settings.translateTargetCode)
        switch packStatus {
        case .installed:
            LabeledContent("Offline language pack", value: "\(target.label) installed")
                .font(Theme.sans(14))
        case .sameLanguage:
            LabeledContent("Offline language pack", value: "Matches device language")
                .font(Theme.sans(14))
        case .unsupported:
            LabeledContent("Offline language pack", value: "Pair unavailable on this OS")
                .font(Theme.sans(14))
        case .supported:
            Button {
                triggerPackDownload(to: target.code)
            } label: {
                HStack {
                    Text(isPreparingPack ? "Downloading \(target.label) pack…" : "Download offline \(target.label) pack")
                    Spacer()
                    if isPreparingPack {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(isPreparingPack)
        }
    }

    private func triggerPackDownload(to targetCode: String) {
        #if canImport(Translation)
        if #available(iOS 26.0, *) {
            let sourceCode = Locale.current.language.languageCode?.identifier ?? "en"
            isPreparingPack = true
            downloadConfig = TranslationSession.Configuration(
                source: Locale.Language(identifier: sourceCode),
                target: Locale.Language(identifier: targetCode)
            )
        }
        #endif
    }

    private func refreshPackStatus() async {
        packStatus = await DictationTranslation.availability(to: settings.translateTargetCode)
    }
}

private struct TranslationDownloadModifier: ViewModifier {
    #if canImport(Translation)
    @Binding var downloadConfig: TranslationSession.Configuration?
    let onComplete: () async -> Void

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.translationTask(downloadConfig) { session in
                try? await session.prepareTranslation()
                downloadConfig = nil
                await onComplete()
            }
        } else {
            content
        }
    }
    #else
    let onComplete: () async -> Void
    func body(content: Content) -> some View { content }
    #endif
}
