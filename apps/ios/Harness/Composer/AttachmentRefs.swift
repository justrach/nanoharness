// AttachmentRefs — how a prompt lists the files attached to it (#436), the
// rule apps/parity/vectors/attachment-refs.json pins and the desktop
// (apps/nano/src/attachment_refs.zig) runs too: after the body, non-image
// files under `fileHeader`, then images under `imageHeader`, one `- <path>`
// line each. Reading classifies every ref before anything renders it: a file
// is a file row, never a picture to decode. Pure: no I/O, no views.

import Foundation

enum AttachmentRefKind: String, Hashable, Sendable {
    case image, file
}

struct AttachmentRef: Hashable, Sendable {
    let path: String
    let kind: AttachmentRefKind
}

enum AttachmentRefs {
    static let imageHeader = "Attached images (local files — open them to view):"
    static let fileHeader = "Attached files (local files — open them to view):"
    /// Older desktop builds' image header; read, never written.
    static let legacyImageHeaders = ["Attached images (local files):"]
    /// A ref under an image header is a picture only with one of these
    /// extensions (any case): older desktop builds listed every file there.
    static let imageExtensions = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff"]
    static let pendingPrefix = "pending://"

    struct Parsed: Equatable, Sendable {
        var text: String
        var refs: [AttachmentRef]
    }

    /// `body` with its attachments listed: files first, then images. With
    /// neither, the body alone. What the body says when the person typed
    /// nothing is the caller's copy.
    static func write(body: String, images: [String], files: [String]) -> String {
        var out = body
        for (header, paths) in [(fileHeader, files), (imageHeader, images)] where !paths.isEmpty {
            out += "\n\n" + header
            for path in paths { out += "\n- " + path }
        }
        return out
    }

    /// Split the refs out of a prompt. A header counts only as a whole line
    /// outside a fenced code block, followed by path lines; a block with a
    /// line that is not a path stays text, and prose after a block stays.
    /// Without a block the text comes back unchanged.
    static func parse(_ text: String) -> Parsed {
        let bytes = Array(text.utf8)
        let newline = UInt8(ascii: "\n")
        func lineEnd(_ from: Int) -> Int { bytes[from...].firstIndex(of: newline) ?? bytes.count }
        func trimCR(_ line: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
            var line = line
            while line.last == UInt8(ascii: "\r") { line = line.dropLast() }
            return line
        }
        var refs: [AttachmentRef] = []
        var body: [UInt8] = []
        var cursor = 0
        var copied = 0
        var fence: UInt8?
        while cursor < bytes.count {
            let at = cursor
            let end = lineEnd(at)
            let line = trimCR(bytes[at..<end])
            cursor = min(end + 1, bytes.count)
            let trimmed = line.drop { $0 == UInt8(ascii: " ") }
            if trimmed.starts(with: "```".utf8) || trimmed.starts(with: "~~~".utf8), let mark = trimmed.first {
                if fence == nil { fence = mark } else if fence == mark { fence = nil }
                continue
            }
            if fence != nil { continue }
            guard let header = headerKind(String(decoding: line, as: UTF8.self)) else { continue }
            // Validate the whole block before taking any of it.
            var block: [AttachmentRef] = []
            var blockEnd = cursor
            var malformed = false
            while blockEnd < bytes.count {
                let entryEnd = lineEnd(blockEnd)
                let entry = trimCR(bytes[blockEnd..<entryEnd])
                guard entry.starts(with: "- ".utf8) else { break }
                let path = String(decoding: entry.dropFirst(2), as: UTF8.self)
                guard validRef(path) else {
                    malformed = true
                    break
                }
                block.append(AttachmentRef(path: path, kind: header == .image && isImagePath(path) ? .image : .file))
                blockEnd = min(entryEnd + 1, bytes.count)
            }
            if malformed || block.isEmpty { continue }
            body += bytes[copied..<at]
            refs += block
            copied = blockEnd
            cursor = blockEnd
        }
        guard !refs.isEmpty else { return Parsed(text: text, refs: []) }
        body += bytes[copied...]
        while let last = body.last, last == newline || last == UInt8(ascii: "\r") { body.removeLast() }
        return Parsed(text: String(decoding: body, as: UTF8.self), refs: refs)
    }

    private static func headerKind(_ line: String) -> AttachmentRefKind? {
        if line == fileHeader { return .file }
        if line == imageHeader || legacyImageHeaders.contains(line) { return .image }
        return nil
    }

    /// The name after the last `/` or `\`.
    static func displayName(_ path: String) -> String {
        let name = path.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? path
        return name.isEmpty ? path : name
    }

    static func isImagePath(_ path: String) -> Bool {
        let name = displayName(path)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return imageExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    /// An absolute path (`/`, a drive letter or `\\server`) or a
    /// `pending://<upload>/<name>` ref, with no control characters or `..`
    /// part, whose extension, if any, is letters and digits only (so
    /// `shot.png and more` is prose, not a path).
    static func validRef(_ path: String) -> Bool {
        let utf8 = Array(path.utf8)
        guard utf8.count <= 4096 else { return false }
        if path.hasPrefix(pendingPrefix) {
            let rest = path.dropFirst(pendingPrefix.count)
            guard let slash = rest.firstIndex(of: "/"), slash != rest.startIndex else { return false }
            let name = rest[rest.index(after: slash)...]
            guard !name.isEmpty, !name.contains("/"), !name.contains("\\") else { return false }
            return plainName(path)
        }
        guard utf8.count >= 2, let last = utf8.last, last != UInt8(ascii: "/"), last != UInt8(ascii: "\\") else { return false }
        let first = utf8[0]
        let drive = utf8.count > 3 && ((first >= 65 && first <= 90) || (first >= 97 && first <= 122))
            && utf8[1] == UInt8(ascii: ":") && (utf8[2] == UInt8(ascii: "/") || utf8[2] == UInt8(ascii: "\\"))
        guard first == UInt8(ascii: "/") || path.hasPrefix("\\\\") || drive else { return false }
        return plainName(path)
    }

    private static func plainName(_ path: String) -> Bool {
        for scalar in path.unicodeScalars where scalar.value < 32 || (scalar.value >= 127 && scalar.value <= 159) {
            return false
        }
        let name = displayName(path)
        if let dot = name.lastIndex(of: ".") {
            let ext = name[name.index(after: dot)...]
            guard !ext.isEmpty, ext.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }) else {
                return false
            }
        }
        return !path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
    }
}
