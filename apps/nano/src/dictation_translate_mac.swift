// On-device Apple Translation CLI helper for CodeGraff macOS global dictation.
// Uses NaturalLanguage for source detection and Apple's Translation framework
// (macOS 26+) for offline on-device translation without any cloud calls.
import Foundation
import NaturalLanguage
#if canImport(Translation) && compiler(>=6.2)
import Translation
#endif

enum HelperError: Error {
    case usage(String)
    case unavailable(String)
}

func stderrPrint(_ message: String) {
    if let data = (message + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

func detectedLanguageCode(for text: String) -> String {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    if let code = recognizer.dominantLanguage?.rawValue, !code.isEmpty, code != "und" {
        return code
    }
    if #available(macOS 13.0, *) {
        return Locale.current.language.languageCode?.identifier ?? "en"
    }
    return Locale.current.languageCode ?? "en"
}

#if canImport(Translation) && compiler(>=6.2)
@available(macOS 26.0, *)
func availabilityStatus(from sourceCode: String, to targetCode: String) async -> LanguageAvailability.Status {
    let source = Locale.Language(identifier: sourceCode)
    let target = Locale.Language(identifier: targetCode)
    if source.languageCode == target.languageCode {
        return .installed
    }
    return await LanguageAvailability().status(from: source, to: target)
}

@available(macOS 26.0, *)
func runCheck(sourceCode: String?, targetCode: String) async -> Int32 {
    let src = sourceCode ?? (Locale.current.language.languageCode?.identifier ?? "en")
    let status = await availabilityStatus(from: src, to: targetCode)
    switch status {
    case .installed:
        print("installed")
    case .supported:
        print("supported")
    case .unsupported:
        print("unsupported")
    @unknown default:
        print("unsupported")
    }
    return 0
}

@available(macOS 26.0, *)
func runTranslate(explicitSource: String?, targetCode: String) async -> Int32 {
    let inputData = FileHandle.standardInput.readDataToEndOfFile()
    guard let raw = String(data: inputData, encoding: .utf8) else {
        stderrPrint("Invalid UTF-8 input")
        return 2
    }
    let trimmed = raw.trimmingCharacters(in: .newlines)
    if trimmed.isEmpty {
        print("")
        return 0
    }
    let sourceCode = explicitSource ?? detectedLanguageCode(for: trimmed)
    let source = Locale.Language(identifier: sourceCode)
    let target = Locale.Language(identifier: targetCode)
    if source.languageCode == target.languageCode {
        FileHandle.standardOutput.write(Data(raw.utf8))
        return 0
    }
    let availability = LanguageAvailability()
    let status = await availability.status(from: source, to: target)
    guard status == .installed else {
        stderrPrint("pack_\(status == .supported ? "not_installed" : "unsupported"):\(sourceCode)->\(targetCode)")
        return 3
    }
    do {
        let session = TranslationSession(installedSource: source, target: target)
        let response = try await session.translate(trimmed)
        FileHandle.standardOutput.write(Data(response.targetText.utf8))
        return 0
    } catch {
        stderrPrint("translate_failed:\(error.localizedDescription)")
        return 4
    }
}
#endif

@main
struct HarnessTranslateCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        var mode: String?
        var target: String?
        var source: String?

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--check":
                mode = "check"
                if i + 1 < args.count {
                    target = args[i + 1]
                    i += 1
                }
            case "--translate":
                mode = "translate"
                if i + 1 < args.count {
                    target = args[i + 1]
                    i += 1
                }
            case "--source":
                if i + 1 < args.count {
                    let s = args[i + 1]
                    if s != "auto" && !s.isEmpty { source = s }
                    i += 1
                }
            default:
                break
            }
            i += 1
        }

        guard let mode, let target, !target.isEmpty else {
            stderrPrint("Usage: harness-translate (--check | --translate) <bcp47> [--source <bcp47|auto>]")
            exit(1)
        }

        #if canImport(Translation) && compiler(>=6.2)
        guard #available(macOS 26.0, *) else {
            if mode == "check" {
                print("unsupported")
                exit(0)
            }
            stderrPrint("Requires macOS 26 or newer for Apple Translation")
            exit(5)
        }

        let code: Int32
        if mode == "check" {
            code = await runCheck(sourceCode: source, targetCode: target)
        } else {
            code = await runTranslate(explicitSource: source, targetCode: target)
        }
        exit(code)
        #else
        _ = source
        if mode == "check" {
            print("unsupported")
            exit(0)
        }
        stderrPrint("Requires macOS 26 or newer for Apple Translation")
        exit(5)
        #endif
    }
}
