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
    private var readingTask: Task<Bool, Never>?
    private var analyzerCancellation: Task<Void, Never>?
    private var finishing = false
    private var stopped = false
    private var lostInput = false
    private var enqueuedPCMBytes = 0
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
        guard !finishing else {
            lostInput = true
            return
        }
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

    /// Call after the capture has delivered its last PCM chunk. `expectedBytes` is the
    /// original Int16 PCM byte count (not WAV file size or bytes after conversion).
    func finishIfComplete(expectedBytes: Int) async -> String? {
        guard !stopped, !finishing else { return nil }
        guard !Task.isCancelled, expectedBytes > 0, expectedBytes == enqueuedPCMBytes,
              !lostInput, pending.isEmpty, let format = analyzerFormat,
              let analyzer, let readingTask else {
            stop()
            return nil
        }

        finishing = true
        onUpdate = nil
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(350)
        if let converter, !flush(converter, into: format, before: deadline) {
            stop()
            return nil
        }
        continuation.finish()

        let transcript = await withTaskGroup(of: Bool.self, returning: String?.self) { group in
            group.addTask {
                do {
                    try Task.checkCancellation()
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                    return await readingTask.value
                } catch {
                    return false
                }
            }
            group.addTask {
                try? await clock.sleep(until: deadline)
                return false
            }

            let finished = await group.next() == true
            group.cancelAll()
            if finished, !Task.isCancelled, !stopped, !lostInput, clock.now < deadline,
               latestText.volatile.isEmpty, !latestText.settled.isEmpty {
                let settled = latestText.settled
                close()
                return settled
            }

            // Cancelling the Swift tasks alone may not unblock SpeechAnalyzer. Cancel it
            // before the group joins, so neither finalization nor the reader is left running.
            stop()
            await analyzerCancellation?.value
            _ = await readingTask.value
            return nil
        }
        return Task.isCancelled ? nil : transcript
    }

    func stop() {
        guard !stopped else { return }
        let analyzer = analyzer
        close()
        if let analyzer {
            analyzerCancellation = Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private func close() {
        stopped = true
        onUpdate = nil
        continuation.finish()
        setupTask?.cancel()
        readingTask?.cancel()
        pending.removeAll()
        pendingBytes = 0
        analyzer = nil
        analyzerFormat = nil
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
            guard !Task.isCancelled else { return }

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
            if format != self.inputFormat {
                guard let converter = AVAudioConverter(from: self.inputFormat, to: format) else {
                    self.fail("no live audio converter")
                    return
                }
                self.converter = converter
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
                    return false
                }
                return !Task.isCancelled && self?.finishing == true
            }

            do {
                try await analyzer.start(inputSequence: input)
            } catch {
                self.fail(error.localizedDescription)
                return
            }
            guard !self.stopped else { return }

            // Publish the ready format and drain the backlog in the same MainActor turn.
            // New appends must never overtake samples collected before start completed.
            self.analyzerFormat = format
            for chunk in self.pending {
                self.feed(chunk)
            }
            self.pending.removeAll()
            self.pendingBytes = 0
        }
    }

    private func feed(_ pcm: Data) {
        guard pcm.count.isMultiple(of: 2),
              let frames = AVAudioFrameCount(exactly: pcm.count / 2), frames > 0,
              let format = analyzerFormat,
              let source = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frames),
              let target = source.int16ChannelData?[0] else {
            lostInput = true
            return
        }
        source.frameLength = frames
        _ = pcm.copyBytes(to: UnsafeMutableRawBufferPointer(start: target, count: pcm.count))

        let buffer: AVAudioPCMBuffer
        if let converter {
            let ratio = format.sampleRate / inputFormat.sampleRate
            guard let capacity = AVAudioFrameCount(exactly: (Double(frames) * ratio).rounded(.up) + 32),
                  let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                lostInput = true
                return
            }
            let inputBox = OneShotConverterInput(source)
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, status in inputBox.next(status) }
            guard error == nil, status == .haveData || status == .inputRanDry,
                  inputBox.wasConsumed, converted.frameLength > 0 else {
                lostInput = true
                return
            }
            buffer = converted
        } else {
            buffer = source
        }

        if enqueue(buffer, in: format) {
            enqueuedPCMBytes += pcm.count
        } else {
            // .bufferingNewest may have evicted an earlier input, not the new one.
            lostInput = true
        }
    }

    private func flush(
        _ converter: AVAudioConverter,
        into format: AVAudioFormat,
        before deadline: ContinuousClock.Instant
    ) -> Bool {
        // A resampler may still hold output at the end of the last source chunk.
        // It contributes no new source bytes, but its output must reach the analyzer.
        while !Task.isCancelled, ContinuousClock().now < deadline {
            guard let tail = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return false }
            var error: NSError?
            let status = converter.convert(to: tail, error: &error) { _, status in
                status.pointee = .endOfStream
                return nil
            }
            guard error == nil, status == .haveData || status == .endOfStream else { return false }
            if tail.frameLength > 0 {
                guard enqueue(tail, in: format) else { return false }
            } else if status == .haveData {
                return false
            }
            if status == .endOfStream { return true }
        }
        return false
    }

    private func enqueue(_ buffer: AVAudioPCMBuffer, in format: AVAudioFormat) -> Bool {
        let startTime = CMTime(value: fedFrames, timescale: CMTimeScale(format.sampleRate))
        fedFrames += AVAudioFramePosition(buffer.frameLength)
        if case .enqueued = continuation.yield(AnalyzerInput(buffer: buffer, bufferStartTime: startTime)) {
            return true
        }
        return false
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

    var wasConsumed: Bool { buffer == nil }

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
