import AVFoundation
import Foundation
import Speech

enum KeyboardSpeech {
    enum SpeechError: Error, LocalizedError {
        case unavailable

        var errorDescription: String? {
            "On-device Speech transcription is unavailable."
        }
    }

    static func transcribeFile(at url: URL, locale: Locale = .current) async throws -> String {
        if #available(iOS 26.0, *) {
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let file = try AVAudioFile(forReading: url)

            async let finalTranscript: String = {
                var segments: [String] = []
                for try await result in transcriber.results {
                    if result.isFinal {
                        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            segments.append(text)
                        }
                    }
                }
                return segments.joined(separator: " ")
            }()

            _ = try await analyzer.analyzeSequence(from: file)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await finalTranscript
        }
        throw SpeechError.unavailable
    }
}
