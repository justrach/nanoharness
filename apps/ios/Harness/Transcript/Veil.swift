// Streaming fade-in veil — a port of crates/ui/src/markdown/veil.rs.
//
// Paint-only: newly appended text dissolves in by multiplying a fading alpha
// into its color. Spans split at chunk boundaries and never change layout.
// A re-attach seeds the baseline so already-streamed text never re-fades.

import Foundation
import SwiftUI

final class RowVeil {
    static let fadeMs = 96

    private struct Span {
        var range: Range<Int>  // character offsets in the row's source text
        var startMs: Double
    }

    private let clock: () -> Double
    private var spans: [Span] = []
    private var coveredLength: Int

    init(seededLength: Int = 0,
         clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime * 1000 }) {
        coveredLength = seededLength
        self.clock = clock
    }

    /// Register growth to `newLength`; the delta becomes a fading span.
    func noteLength(_ newLength: Int) {
        guard newLength > coveredLength else { return }
        let now = clock()
        // Appends are in order. A burst only adds new spans, never more
        // time to the words the reader can already see.
        spans.removeAll { now - $0.startMs >= Double(Self.fadeMs) }
        spans.append(Span(range: coveredLength..<newLength, startMs: now))
        coveredLength = newLength
    }

    var isFading: Bool {
        guard let last = spans.last else { return false }
        return clock() - last.startMs < Double(Self.fadeMs)
    }

    /// Start with readable text and ease the remaining contrast in.
    static func opacity(progress: Double) -> Double {
        let left = 1 - min(max(progress, 0), 1)
        return 1 - 0.28 * left * left * left
    }

    /// The veil as contiguous (range, alpha) segments over a text of
    /// `totalLength` characters — settled text alpha 1, fading spans partial.
    /// Drives the Text-concatenation render path (rounded code washes need
    /// per-segment Text pieces, not AttributedString mutation).
    func segments(totalLength: Int) -> [(range: Range<Int>, alpha: Double)] {
        let now = clock()
        var out: [(Range<Int>, Double)] = []
        var cursor = 0
        for span in spans where now - span.startMs < Double(Self.fadeMs) {
            let lower = min(span.range.lowerBound, totalLength)
            let upper = min(span.range.upperBound, totalLength)
            if lower > cursor {
                out.append((cursor..<lower, 1))
            }
            if upper > lower {
                let progress = (now - span.startMs) / Double(Self.fadeMs)
                out.append((lower..<upper, Self.opacity(progress: progress)))
            }
            cursor = max(cursor, upper)
        }
        if cursor < totalLength {
            out.append((cursor..<totalLength, 1))
        }
        return out
    }

    /// Multiply fading alphas into an AttributedString whose characters map
    /// 1:1 onto the veiled source range starting at `sourceOffset`.
    func apply(to attr: inout AttributedString, sourceOffset: Int) {
        let now = clock()
        let length = attr.characters.count
        for span in spans {
            let progress = (now - span.startMs) / Double(Self.fadeMs)
            if progress >= 1 { continue }
            let alpha = Self.opacity(progress: progress)
            let lo = max(0, span.range.lowerBound - sourceOffset)
            let hi = min(length, span.range.upperBound - sourceOffset)
            guard lo < hi,
                  let start = attr.characters.index(attr.startIndex, offsetBy: lo, limitedBy: attr.endIndex),
                  let end = attr.characters.index(attr.startIndex, offsetBy: hi, limitedBy: attr.endIndex)
            else { continue }
            for run in attr[start..<end].runs {
                let base: Color = attr[run.range].foregroundColor ?? Theme.text
                // `.opacity` multiplies into the existing alpha — paint only.
                attr[run.range].foregroundColor = base.opacity(alpha)
            }
        }
    }
}
