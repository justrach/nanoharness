// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import AVFoundation
import CoreMedia
import Foundation
import Speech

/// Streams live PCM audio chunks from `KeyboardWebCapture` into an already-installed Apple
/// `SpeechAnalyzer` so the recording bar shows real-time settled + volatile words while talking.
/// Never triggers model downloads; if no model is installed locally, returns `nil` cleanly.
@available(iOS 26.0, *)
@MainActor
final class AppleLiveTranscriber {
    struct LiveText: Equatable, Sendable {
        var settled: String = ""
        var volatile: String = ""

        var combined: String {
            [settled, volatile]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
    }

    var onUpdate: ((LiveText) -> Void)?
    var onFailure: ((String) -> Void)?

    private(set) var latestText = LiveText()

    private let locale: Locale
    private let moduleKind: KeyboardSpeech.ModuleKind
    private let inputFormat: AVAudioFormat
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var pending: [Data] = []
    private var pendingBytes = 0
    private let input: AsyncStream<AnalyzerInput>
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private var analyzer: SpeechAnalyzer?
    private var setupTask: Task<Void, Never>?
    private var readingTask: Task<Void, Never>?
    private var stopped = false
    private var fedFrames: AVAudioFramePosition = 0
    private var settledChunks: [String] = []

    static let maximumPendingSeconds: Double = 4

    init?(locale: Locale, moduleKind: KeyboardSpeech.ModuleKind, sampleRate: Double) {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        ) else {
            return nil
        }
        self.locale = locale
        self.moduleKind = moduleKind
        self.inputFormat = format
        (self.input, self.continuation) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(64))
        start()
    }

    func append(_ pcm: Data) {
        guard !stopped, !pcm.isEmpty else { return }
        guard analyzerFormat != nil else {
            pending.append(pcm)
            pendingBytes += pcm.count
            if Double(pendingBytes / 2) / inputFormat.sampleRate > Self.maximumPendingSeconds {
                fail("live analyzer prepare timed out")
            }
            return
        }
        feed(pcm)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        onUpdate = nil
        continuation.finish()
        setupTask?.cancel()
        readingTask?.cancel()
        pending.removeAll()
        pendingBytes = 0
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
        converter = nil
    }

    private func start() {
        let locale = locale
        let moduleKind = moduleKind
        let input = input

        setupTask = Task { [weak self] in
            let modules: [any SpeechModule]
            let speech: SpeechTranscriber?
            let dictation: DictationTranscriber?

            switch moduleKind {
            case .speech:
                let t = SpeechTranscriber(
                    locale: locale,
                    transcriptionOptions: [],
                    reportingOptions: [.volatileResults, .fastResults],
                    attributeOptions: []
                )
                speech = t
                dictation = nil
                modules = [t]
            case .dictation:
                let t = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
                speech = nil
                dictation = t
                modules = [t]
            }

            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
                self?.fail("no live audio format")
                return
            }

            let analyzer = SpeechAnalyzer(
                modules: modules,
                options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
            )
            do {
                try await analyzer.prepareToAnalyze(in: format)
            } catch {
                self?.fail(error.localizedDescription)
                return
            }

            guard let self, !self.stopped else {
                await analyzer.cancelAndFinishNow()
                return
            }

            self.analyzer = analyzer
            self.analyzerFormat = format
            if format != self.inputFormat {
                self.converter = AVAudioConverter(from: self.inputFormat, to: format)
            }

            self.readingTask = Task { [weak self] in
                do {
                    if let speech {
                        for try await result in speech.results {
                            self?.receive(String(result.text.characters), isFinal: result.isFinal)
                        }
                    } else if let dictation {
                        for try await result in dictation.results {
                            self?.receive(String(result.text.characters), isFinal: result.isFinal)
                        }
                    }
                } catch {
                    self?.fail(error.localizedDescription)
                }
            }

            do {
                try await analyzer.start(inputSequence: input)
            } catch {
                self.fail(error.localizedDescription)
                return
            }

            let held = self.pending
            self.pending.removeAll()
            self.pendingBytes = 0
            for (index, chunk) in held.enumerated() {
                guard !self.stopped else { break }
                self.feed(chunk)
                if index.isMultiple(of: 8), index + 1 < held.count {
                    await Task.yield()
                }
            }
        }
    }

    private func feed(_ pcm: Data) {
        let frames = pcm.count / 2
        guard frames > 0, let format = analyzerFormat,
              let source = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frames)) else {
            return
        }
        source.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, let target = source.int16ChannelData?[0] else { return }
            memcpy(target, base, frames * 2)
        }

        let buffer: AVAudioPCMBuffer
        if let converter {
            let ratio = format.sampleRate / inputFormat.sampleRate
            let capacity = AVAudioFrameCount((Double(frames) * ratio).rounded(.up) + 32)
            guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            let inputBox = OneShotConverterInput(source)
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in inputBox.next(status) }
            guard error == nil, converted.frameLength > 0 else { return }
            buffer = converted
        } else {
            buffer = source
        }

        let startTime = CMTime(value: fedFrames, timescale: CMTimeScale(format.sampleRate))
        fedFrames += AVAudioFramePosition(buffer.frameLength)
        continuation.yield(AnalyzerInput(buffer: buffer, bufferStartTime: startTime))
    }

    private func receive(_ rawText: String, isFinal: Bool) {
        guard !stopped else { return }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            if !trimmed.isEmpty {
                settledChunks.append(trimmed)
            }
            latestText = LiveText(settled: settledChunks.joined(separator: " "), volatile: "")
        } else {
            latestText = LiveText(settled: settledChunks.joined(separator: " "), volatile: trimmed)
        }
        onUpdate?(latestText)
    }

    private func fail(_ reason: String) {
        guard !stopped else { return }
        let callback = onFailure
        stop()
        callback?(reason)
    }
}

private final class OneShotConverterInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard let buffer else {
            status.pointee = .noDataNow
            return nil
        }
        self.buffer = nil
        status.pointee = .haveData
        return buffer
    }
}
