import Foundation

/// Writes streamed 16-bit mono little-endian PCM chunks directly to a WAV file on disk so
/// keyboard dictation does not retain full recordings in extension memory.
final class StreamingWavFileWriter {
    static let headerByteCount = 44

    let url: URL
    let sampleRate: Int
    private(set) var pcmByteCount: Int = 0
    private(set) var maxPeak: Float = 0

    private let handle: FileHandle
    private var finalized = false

    init(url: URL, sampleRate: Int) throws {
        self.url = url
        self.sampleRate = max(8_000, sampleRate)
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(count: Self.headerByteCount))
        self.handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    var durationSeconds: TimeInterval {
        Double(pcmByteCount / 2) / Double(sampleRate)
    }

    func append(pcm16Data: Data, peak: Float = 0) throws {
        guard !finalized, !pcm16Data.isEmpty else { return }
        try handle.write(contentsOf: pcm16Data)
        pcmByteCount += pcm16Data.count
        if peak > maxPeak {
            maxPeak = peak
        }
    }

    @discardableResult
    func finalize() throws -> Int {
        guard !finalized else { return pcmByteCount }
        finalized = true
        let header = Self.makeWavHeader(pcmByteCount: pcmByteCount, sampleRate: sampleRate)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header)
        try handle.synchronize()
        try handle.close()
        return pcmByteCount
    }

    func abortAndDelete() {
        if !finalized {
            finalized = true
            try? handle.close()
        }
        try? FileManager.default.removeItem(at: url)
    }

    static func makeWavHeader(pcmByteCount: Int, sampleRate: Int) -> Data {
        var header = Data(capacity: headerByteCount)
        let clampedRate = UInt32(max(8_000, sampleRate))
        let dataSize = UInt32(clamping: max(0, pcmByteCount))
        let riffSize = UInt32(clamping: 36 + max(0, pcmByteCount))
        let byteRate = clampedRate * 2

        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            header.append(Data(bytes: &le, count: MemoryLayout<T>.size))
        }

        header.append(contentsOf: "RIFF".utf8)
        appendLE(riffSize)
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(clampedRate)
        appendLE(byteRate)
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        header.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        return header
    }

    deinit {
        if !finalized {
            try? handle.close()
        }
    }
}
