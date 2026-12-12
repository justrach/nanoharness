import Foundation
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

struct TranslationTarget: Identifiable, Hashable, Sendable {
    let code: String
    let label: String
    let shortCode: String

    var id: String { code }
    var badge: String { "-> \(shortCode)" }

    static let all: [TranslationTarget] = [
        TranslationTarget(code: "en", label: "English", shortCode: "EN"),
        TranslationTarget(code: "es", label: "Spanish", shortCode: "ES"),
        TranslationTarget(code: "fr", label: "French", shortCode: "FR"),
        TranslationTarget(code: "de", label: "German", shortCode: "DE"),
        TranslationTarget(code: "ja", label: "Japanese", shortCode: "JA"),
        TranslationTarget(code: "zh-Hans", label: "Chinese (Simplified)", shortCode: "ZH"),
        TranslationTarget(code: "ko", label: "Korean", shortCode: "KO"),
        TranslationTarget(code: "pt", label: "Portuguese", shortCode: "PT"),
        TranslationTarget(code: "it", label: "Italian", shortCode: "IT"),
        TranslationTarget(code: "hi", label: "Hindi", shortCode: "HI"),
    ]

    static func find(code: String) -> TranslationTarget {
        all.first { $0.code.caseInsensitiveCompare(code) == .orderedSame } ?? all[1]
    }
}

enum DictationTranslation {
    enum PackStatus: Equatable, Sendable {
        case installed
        case supported
        case unsupported
        case sameLanguage
    }

    enum Result: Equatable, Sendable {
        case translated(String)
        case unchanged(String)
        case packNotInstalled(source: String, target: String)
        case failed(String)
    }

    static func detectSourceLanguage(for text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Locale.current.language.languageCode?.identifier ?? "en"
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        if let lang = recognizer.dominantLanguage, lang != .undetermined {
            return lang.rawValue
        }
        return Locale.current.language.languageCode?.identifier ?? "en"
    }

    static func isSameBaseLanguage(_ lhs: String, _ rhs: String) -> Bool {
        let l = Locale.Language(identifier: lhs).languageCode?.identifier ?? lhs.lowercased()
        let r = Locale.Language(identifier: rhs).languageCode?.identifier ?? rhs.lowercased()
        return l.caseInsensitiveCompare(r) == .orderedSame
    }

    static func availability(from explicitSource: String? = nil, to targetCode: String) async -> PackStatus {
        let srcCode = explicitSource ?? (Locale.current.language.languageCode?.identifier ?? "en")
        if isSameBaseLanguage(srcCode, targetCode) {
            return .sameLanguage
        }
        #if canImport(Translation)
        if #available(iOS 26.0, *) {
            let source = Locale.Language(identifier: srcCode)
            let target = Locale.Language(identifier: targetCode)
            let status = await LanguageAvailability().status(from: source, to: target)
            switch status {
            case .installed:
                return .installed
            case .supported:
                return .supported
            case .unsupported:
                return .unsupported
            @unknown default:
                return .unsupported
            }
        }
        #endif
        return .unsupported
    }

    static func translateIfInstalled(
        _ text: String,
        explicitSource: String? = nil,
        targetCode: String
    ) async -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unchanged(text) }

        let srcCode = explicitSource ?? detectSourceLanguage(for: trimmed)
        if isSameBaseLanguage(srcCode, targetCode) {
            return .unchanged(text)
        }

        #if canImport(Translation)
        if #available(iOS 26.0, *) {
            let source = Locale.Language(identifier: srcCode)
            let target = Locale.Language(identifier: targetCode)
            let status = await LanguageAvailability().status(from: source, to: target)
            guard status == .installed else {
                return .packNotInstalled(source: srcCode, target: targetCode)
            }
            do {
                let session = TranslationSession(installedSource: source, target: target)
                let response = try await session.translate(trimmed)
                let output = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                return .translated(output.isEmpty ? trimmed : output)
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        #endif
        return .failed("Translation requires iOS 26.")
    }
}
