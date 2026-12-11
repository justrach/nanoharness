import Foundation
import Observation
import Speech

@MainActor
@Observable
final class KeyboardSpeechPreparation {
    enum State: Equatable {
        case idle
        case checking
        case downloading(Double)
        case ready
        case unavailable(String)
    }

    static let shared = KeyboardSpeechPreparation()

    private(set) var state: State = .idle
    private(set) var resolvedLocaleIdentifier: String?
    private var activeTask: Task<Void, Never>?

    var isReady: Bool {
        state == .ready
    }

    var statusText: String {
        switch state {
        case .idle:
            "On-device speech model not checked yet"
        case .checking:
            "Checking on-device speech model…"
        case .downloading(let progress):
            if progress > 0.02 {
                "Downloading on-device speech model (\(Int((progress * 100).rounded()))%)…"
            } else {
                "Downloading on-device speech model…"
            }
        case .ready:
            if let resolvedLocaleIdentifier {
                "On-device speech model ready (\(resolvedLocaleIdentifier))"
            } else {
                "On-device speech model ready"
            }
        case .unavailable(let reason):
            reason
        }
    }

    func prepareIfNeeded(retry: Bool = false) {
        if !retry {
            if case .ready = state { return }
            if activeTask != nil { return }
        }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runPreparation()
            self.activeTask = nil
        }
    }

    private func runPreparation() async {
        state = .checking

        guard let target = await resolveModules() else {
            resolvedLocaleIdentifier = nil
            // Keep SFSpeechRecognizer on-device fallback available when newer modules aren't reported (e.g. simulator).
            let recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
            if let recognizer, recognizer.isAvailable {
                resolvedLocaleIdentifier = recognizer.locale.identifier
                state = .ready
            } else {
                state = .unavailable("On-device speech assets unavailable on this device.")
            }
            return
        }

        resolvedLocaleIdentifier = target.locale.identifier

        let currentStatus = await AssetInventory.status(forModules: target.modules)
        if currentStatus == .installed {
            await reserveLocale(target.locale)
            state = .ready
            return
        }
        if currentStatus == .unsupported {
            state = .unavailable("On-device speech doesn't support \(target.locale.identifier) yet.")
            return
        }

        await reserveLocale(target.locale)

        do {
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: target.modules) else {
                let recheck = await AssetInventory.status(forModules: target.modules)
                state = recheck == .installed
                    ? .ready
                    : .unavailable("Speech assets pending system download.")
                return
            }

            state = .downloading(request.progress.fractionCompleted)

            let progressTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    self?.state = .downloading(request.progress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            defer { progressTask.cancel() }

            var timedOut = false
            let downloadTask = Task { @MainActor in
                try await request.downloadAndInstall()
            }
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled {
                    timedOut = true
                    downloadTask.cancel()
                }
            }
            defer { timeoutTask.cancel() }
            do {
                try await downloadTask.value
            } catch is CancellationError where timedOut {
                // Handled below via timedOut check.
            }
            timeoutTask.cancel()

            let finalStatus = await AssetInventory.status(forModules: target.modules)
            if finalStatus == .installed {
                state = .ready
            } else if timedOut {
                state = .unavailable("Download continuing in background. Tap Retry in a moment.")
            } else {
                state = .unavailable("Speech model not finished downloading.")
            }
        } catch {
            let finalStatus = await AssetInventory.status(forModules: target.modules)
            if finalStatus == .installed {
                state = .ready
            } else {
                state = .unavailable("Download paused: \(error.localizedDescription)")
            }
        }
    }

    private struct ResolvedModules {
        let locale: Locale
        let modules: [any SpeechModule]
    }

    private func resolveModules() async -> ResolvedModules? {
        var candidates: [Locale] = [.current]
        for id in Locale.preferredLanguages.prefix(3) {
            candidates.append(Locale(identifier: id))
        }
        candidates.append(Locale(identifier: "en-US"))

        if SpeechTranscriber.isAvailable {
            for candidate in candidates {
                if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: candidate) {
                    let module = SpeechTranscriber(locale: supported, preset: .transcription)
                    return ResolvedModules(locale: supported, modules: [module])
                }
            }
        }

        for candidate in candidates {
            if let supported = await DictationTranscriber.supportedLocale(equivalentTo: candidate) {
                let module = DictationTranscriber(locale: supported, preset: .longDictation)
                return ResolvedModules(locale: supported, modules: [module])
            }
        }

        return nil
    }

    private func reserveLocale(_ locale: Locale) async {
        let bcp = locale.identifier(.bcp47)
        var reserved = await AssetInventory.reservedLocales
        guard !reserved.contains(where: { $0.identifier(.bcp47) == bcp }) else { return }
        let limit = AssetInventory.maximumReservedLocales
        while reserved.count >= max(1, limit), let oldest = reserved.first {
            reserved.removeFirst()
            _ = await AssetInventory.release(reservedLocale: oldest)
        }
        _ = try? await AssetInventory.reserve(locale: locale)
    }
}
