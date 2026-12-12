// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import Foundation

/// Captures the context around an inserted dictation so "Undo" only deletes the exact
/// dictated span even if the cursor moved within or beside it, and refuses if surrounding text
/// changed or text is selected.
struct DictationUndo: Equatable, Sendable {
    let text: String
    let before: String
    let after: String

    struct Plan: Equatable, Sendable {
        /// UTF-16 offset from current cursor to the end of the dictated text.
        var toEnd: Int
        /// Character count to delete backward from the end of the dictated text.
        var deleteCount: Int
        /// UTF-16 offset from the insertion start back to where the cursor sat before Undo.
        var back: Int
    }

    func plan(before current: String, after following: String, selected: String?) -> Plan? {
        guard selected?.isEmpty ?? true, !text.isEmpty else { return nil }
        let window = Array(current) + Array(following)
        let cursor = current.count
        let dictation = Array(text)
        let n = dictation.count
        var start = 0
        var end = 0

        if let found = Self.onlyIndex(of: dictation, in: window) {
            start = found
            end = found + n
        } else {
            // Single-line fields can omit leading spaces before the sentence.
            let core = Array(text.drop(while: \.isWhitespace))
            guard core.count < n, Self.onlyIndex(of: core, in: window) == 0 else { return nil }
            end = core.count
        }

        let shownBefore = String(window[..<start])
        let shownAfter = String(window[end...])
        guard shownBefore.hasSuffix(before) || before.hasSuffix(shownBefore),
              shownAfter.hasPrefix(after) || after.hasPrefix(shownAfter) else {
            return nil
        }

        let toEnd = end >= cursor
            ? String(window[cursor..<end]).utf16.count
            : -String(window[end..<cursor]).utf16.count
        let back: Int
        if cursor < start {
            back = -String(window[cursor..<start]).utf16.count
        } else if cursor > end {
            back = String(window[end..<cursor]).utf16.count
        } else {
            back = 0
        }
        return Plan(toEnd: toEnd, deleteCount: end - start, back: back)
    }

    private static func onlyIndex(of part: [Character], in window: [Character]) -> Int? {
        guard !part.isEmpty, window.count >= part.count else { return nil }
        var match: Int?
        for start in 0...(window.count - part.count) {
            if window[start..<(start + part.count)].elementsEqual(part) {
                if match != nil { return nil }
                match = start
            }
        }
        return match
    }
}
