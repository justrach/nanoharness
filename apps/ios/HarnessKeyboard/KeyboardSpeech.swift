// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import AVFoundation
import Foundation
import Speech

enum KeyboardSpeech {
    enum ModuleKind: Equatable, Sendable {
        case speech
        case dictation
    }

    struct ResolvedLocale: Equatable, Sendable {
        let locale: Locale
        let moduleKind: ModuleKind
        let isInstalled: Bool
    }

    enum SpeechError: Error, LocalizedError {
        case noLocale
        case modelNotInstalled(String)
        case empty
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .noLocale:
                "On-device Speech doesn't support this language on this iPhone."
            case .modelNotInstalled(let id):
                "Download Apple Speech assets for \(id) or open CodeGraff."
            case .empty:
                "Didn't catch anything."
            case .failed(let message):
                message
            }
        }
    }

    @available(iOS 26.0, *)
    static func resolveLocale(preferred: Locale = .current) async -> ResolvedLocale? {
        var candidates: [Locale] = [preferred]
        for id in Locale.preferredLanguages.prefix(3) {
            candidates.append(Locale(identifier: id))
        }
        candidates.append(Locale(identifier: "en-US"))

        if SpeechTranscriber.isAvailable {
            let installed = await SpeechTranscriber.installedLocales
            for candidate in candidates {
                if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: candidate) {
                    let bcp = supported.identifier(.bcp47)
                    let isInstalled = installed.contains { $0.identifier(.bcp47) == bcp }
                    return ResolvedLocale(locale: supported, moduleKind: .speech, isInstalled: isInstalled)
                }
            }
        }

        let dictationInstalled = await DictationTranscriber.installedLocales
        for candidate in candidates {
            if let supported = await DictationTranscriber.supportedLocale(equivalentTo: candidate) {
                let bcp = supported.identifier(.bcp47)
                let isInstalled = dictationInstalled.contains { $0.identifier(.bcp47) == bcp }
                return ResolvedLocale(locale: supported, moduleKind: .dictation, isInstalled: isInstalled)
            }
        }

        return nil
    }

    static func transcribeFile(
        at url: URL,
        locale: Locale = .current,
        hints: [String] = []
    ) async throws -> String {
        if #available(iOS 26.0, *) {
            do {
                return try await transcribeWithSpeechAnalyzer(at: url, preferredLocale: locale, hints: hints)
            } catch SpeechError.empty {
                throw SpeechError.empty
            } catch {
                // Fall back to SFSpeechRecognizer if SpeechAnalyzer assets or locales aren't available inside extension.
                if let fallback = try? await transcribeWithSFSpeechRecognizer(at: url, locale: locale),
                   !fallback.isEmpty {
                    return fallback
                }
                throw error
            }
        }
        if let fallback = try? await transcribeWithSFSpeechRecognizer(at: url, locale: locale),
           !fallback.isEmpty {
            return fallback
        }
        throw SpeechError.noLocale
    }

    @available(iOS 26.0, *)
    private static func transcribeWithSpeechAnalyzer(
        at url: URL,
        preferredLocale: Locale,
        hints: [String]
    ) async throws -> String {
        guard let resolved = await resolveLocale(preferred: preferredLocale) else {
            throw SpeechError.noLocale
        }

        try await ensureAssetsInstalled(for: resolved)

        let file = try AVAudioFile(forReading: url)
        switch resolved.moduleKind {
        case .speech:
            let transcriber = SpeechTranscriber(locale: resolved.locale, preset: .transcription)
            let analyzer = SpeechAnalyzer(
                modules: [transcriber],
                options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
            )
            if !hints.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = hints
                try? await analyzer.setContext(context)
            }
            async let transcriptTask: String = {
                var segments: [String] = []
                for try await result in transcriber.results where result.isFinal {
                    let s = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty { segments.append(s) }
                }
                return segments.joined(separator: " ")
            }()
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
            let joined = try await transcriptTask
            guard !joined.isEmpty else { throw SpeechError.empty }
            return joined

        case .dictation:
            let transcriber = DictationTranscriber(locale: resolved.locale, preset: .longDictation)
            let analyzer = SpeechAnalyzer(
                modules: [transcriber],
                options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
            )
            if !hints.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = hints
                try? await analyzer.setContext(context)
            }
            async let transcriptTask: String = {
                var segments: [String] = []
                for try await result in transcriber.results where result.isFinal {
                    let s = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty { segments.append(s) }
                }
                return segments.joined(separator: " ")
            }()
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
            let joined = try await transcriptTask
            guard !joined.isEmpty else { throw SpeechError.empty }
            return joined
        }
    }

    @available(iOS 26.0, *)
    private static func ensureAssetsInstalled(for resolved: ResolvedLocale) async throws {
        let modules: [any SpeechModule] = switch resolved.moduleKind {
        case .speech: [SpeechTranscriber(locale: resolved.locale, preset: .transcription)]
        case .dictation: [DictationTranscriber(locale: resolved.locale, preset: .longDictation)]
        }

        let status = await AssetInventory.status(forModules: modules)
        if status == .installed {
            return
        }
        guard status != .unsupported else {
            throw SpeechError.noLocale
        }

        await reserveLocale(resolved.locale)
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules) else {
            return
        }
        try await request.downloadAndInstall()
    }

    @available(iOS 26.0, *)
    private static func reserveLocale(_ locale: Locale) async {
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

    private static func transcribeWithSFSpeechRecognizer(at url: URL, locale: Locale) async throws -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw SpeechError.modelNotInstalled(locale.identifier)
        }
        let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else {
            throw SpeechError.noLocale
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        return try await withCheckedThrowingContinuation { cont in
            let lock = NSLock()
            var finished = false
            var task: SFSpeechRecognitionTask?

            let complete: (Result<String, Error>) -> Void = { result in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                task = nil
                cont.resume(with: result)
            }

            task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    complete(.failure(SpeechError.failed(error.localizedDescription)))
                    return
                }
                guard let result, result.isFinal else { return }
                let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                complete(text.isEmpty ? .failure(SpeechError.empty) : .success(text))
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 10) {
                lock.lock()
                let pending = !finished
                let currentTask = task
                lock.unlock()
                if pending {
                    currentTask?.cancel()
                    complete(.failure(SpeechError.failed("Speech recognition timed out.")))
                }
            }
        }
    }
}
